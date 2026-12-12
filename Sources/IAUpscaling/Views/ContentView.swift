import SwiftUI
import UpscaleCore

/// One window, top to bottom: file, before/after preview, settings, export.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            DropZoneView(model: model, isTargeted: isDropTargeted)
            Divider()
            PreviewSection(model: model)
            Divider()
            SettingsPanel(model: model)
                .disabled(model.isExporting)
            Divider()
            ExportBar(model: model)
        }
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 700, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.isExporting, let url = urls.first(where: \.isFileURL) else { return false }
            Task { await model.open(url) }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted && !model.isExporting
        }
    }
}

/// Minimal stage (Task 3 replaces the layout): the original frame at the
/// window start, the render progress, or the comparison player; below it the
/// window slider and "Vista previa (20 s)" / "Cancelar".
private struct PreviewSection: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 240)
                .background(.black)
                .clipped()
            Divider()
            timeline
        }
    }

    @ViewBuilder private var stage: some View {
        if let input = model.input, case let .ready(clipURL, range) = model.previewState {
            ComparePlayerView(source: input.url, sourceRange: range, processed: clipURL)
        } else {
            ZStack {
                if let frame = model.stageFrame {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Text(model.input == nil ? "Abre un vídeo para ver la vista previa" : "Cargando fotograma…")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.45))
                }
                if case let .rendering(fraction) = model.previewState {
                    ProgressView(value: fraction) {
                        Text("Procesando vista previa…")
                    }
                    .frame(width: 260)
                    .padding(14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("Progreso de la vista previa")
                }
            }
        }
    }

    private var timeline: some View {
        let total = max(model.input?.duration.seconds ?? 0, 0)
        let latest = max(total - model.previewDuration, 0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Slider(value: $model.previewStart, in: 0...max(latest, 0.01))
                    .disabled(model.input == nil || model.isExporting || latest == 0)
                    .accessibilityLabel("Inicio de la vista previa")
                Text("\(DisplayFormat.timecode(model.previewStart)) – "
                     + DisplayFormat.timecode(model.previewStart + model.previewDuration))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if model.previewState.isRendering {
                    Button("Cancelar") { model.cancelPreview() }
                        .accessibilityLabel("Cancelar la vista previa")
                } else {
                    Button("Vista previa (20 s)") { model.renderPreview() }
                        .disabled(!model.canRenderPreview)
                        .accessibilityLabel("Generar vista previa de 20 segundos")
                }
            }
            if case let .failed(message) = model.previewState {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if let error = model.stageError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if let estimate = model.estimatedExportDuration {
                Label("Exportación estimada: ≈ \(DisplayFormat.clock(Double(estimate.components.seconds)))", systemImage: "clock")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
