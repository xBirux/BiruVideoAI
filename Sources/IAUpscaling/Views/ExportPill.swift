import SwiftUI
import UpscaleCore

/// Bottom right: "Exportar" (the one prominent action, with the estimated
/// time once a preview measured it). While exporting it morphs into a glass
/// pill with progress, time left and "Cancelar". The result of the last
/// export is `ExportResultCard`, over the stage.
struct ExportPill: View {
    let model: AppModel
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer {
            if model.isExporting {
                progressPill
                    .glassEffectID("export", in: glass)
            } else {
                exportButton
                    .glassEffectID("export", in: glass)
            }
        }
        .animation(.smooth(duration: 0.35), value: model.isExporting)
    }

    // MARK: Exportar

    private var exportButton: some View {
        Button {
            model.chooseDestinationAndExport()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.and.arrow.up")
                    .font(.title2.weight(.semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Exportar")
                        .font(.title3.weight(.bold))
                    Text(detail)
                        .font(.callout)
                        .monospacedDigit()
                        .opacity(0.85)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.bold))
                    .opacity(0.7)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.extraLarge)
        .disabled(!model.canExport)
        .help("Elige dónde guardar el vídeo final (⌘E)")
        .accessibilityLabel("Exportar")
        .accessibilityValue(detail)
    }

    /// "Unos 410 MB · ≈ 12 min"; the time only once a preview measured it.
    private var detail: String {
        guard case let .success(plan)? = model.plan else { return "Revisa los ajustes" }
        let size = "Unos " + plan.estimatedBytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "es_ES")))
        guard let estimate = model.estimatedExportDuration else { return size }
        return "\(size) · ≈ \(Self.approximate(estimate))"
    }

    /// "40 s" under a minute (at least 1 s); above it, minutes rounded to the
    /// nearest: "1 min" (61 s), "2 min" (90 s), "1 h 05 min".
    nonisolated static func approximate(_ duration: Duration) -> String {
        let seconds = max(Int(duration.components.seconds), 1)
        if seconds < 60 { return "\(seconds) s" }
        let minutes = Int((Double(seconds) / 60).rounded(.toNearestOrAwayFromZero))
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }

    // MARK: Exporting

    private var progressPill: some View {
        let progress = model.progress ?? ExportProgress(fraction: 0, framesPerSecond: 0, remaining: nil)
        let fraction = min(max(progress.fraction, 0), 1)
        let percent = Int((fraction * 100).rounded(.down))
        return HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 4)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth, value: fraction)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Exportando · \(percent) %")
                    .font(.headline)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(remainingLine(progress))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Cancelar") { model.cancel() }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancelar la exportación")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 70)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Progreso de la exportación")
        .accessibilityValue("\(percent) %, \(remainingLine(progress))")
    }

    /// "Quedan 26 min · 3,8 fps".
    private func remainingLine(_ progress: ExportProgress) -> String {
        let remaining = DisplayFormat.remaining(progress.remaining)
        let speed = progress.framesPerSecond.formatted(.number.precision(.fractionLength(1))
            .locale(Locale(identifier: "es_ES")))
        return remaining.prefix(1).uppercased() + remaining.dropFirst() + " · \(speed) fps"
    }
}

/// The last export's result, floating over the bottom right of the stage so
/// the inspector keeps its layout: "¡Listo!" with "Mostrar en Finder" and the
/// warnings, or the error. Dismissable; hidden while exporting.
struct ExportResultCard: View {
    let model: AppModel

    var body: some View {
        Group {
            if let url = model.exportedURL, !model.isExporting {
                DoneCard(url: url, warnings: model.exportWarnings) { model.dismissExportResult() }
            } else if let error = model.exportError, !model.isExporting {
                ErrorCard(message: error) { model.dismissExportResult() }
            }
        }
        .frame(maxWidth: 380)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(.smooth(duration: 0.3), value: model.exportedURL)
        .animation(.smooth(duration: 0.3), value: model.exportError)
    }
}

/// "¡Listo!" with the file, its warnings and "Mostrar en Finder".
private struct DoneCard: View {
    let url: URL
    let warnings: [String]
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("¡Listo! Vídeo exportado")
                        .font(.headline)
                    Text(url.lastPathComponent)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.path(percentEncoded: false))
                }
                Spacer(minLength: 0)
                DismissButton(action: dismiss)
            }
            ForEach(warnings, id: \.self) { warning in
                InlineError(text: warning)
            }
            Button {
                Panels.revealInFinder(url)
            } label: {
                Label("Mostrar en Finder", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .accessibilityLabel("Mostrar el vídeo exportado en Finder")
        }
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Layout.cardRadius))
    }
}

private struct ErrorCard: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .font(.title2)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("No se pudo exportar")
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            DismissButton(action: dismiss)
        }
        .padding(16)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Layout.cardRadius))
    }
}

private struct DismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .help("Ocultar")
        .accessibilityLabel("Ocultar el resultado")
    }
}
