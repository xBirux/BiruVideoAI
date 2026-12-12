import SwiftUI
import UpscaleCore

/// The picture: the original frame at the start of the preview window, or
/// the comparison player once a preview is ready. Aspect-fit on the dark
/// backdrop, with the render's progress and any error floating on top.
struct StageView: View {
    let model: AppModel

    var body: some View {
        ZStack {
            if let input = model.input, case let .ready(clipURL, range) = model.previewState {
                ComparePlayerView(source: input.url, sourceRange: range, processed: clipURL,
                                  isSuspended: model.isExporting)
                    .transition(.opacity)
            } else {
                still
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.smooth(duration: 0.35), value: model.previewState.isReady)
    }

    private var still: some View {
        GeometryReader { geo in
            let rect = CompareGeometry.fitRect(aspect: model.stageFrame.map { CGSize(width: $0.width, height: $0.height) },
                                               in: geo.size)
            ZStack {
                if let frame = model.stageFrame, rect.width > 0 {
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(RoundedRectangle(cornerRadius: Layout.pictureRadius))
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 10)
                        .position(x: rect.midX, y: rect.midY)
                        .accessibilityLabel("Fotograma original en el inicio de la vista previa")
                    // Not under the export result card (bottom right of the stage).
                    if model.previewState == .idle, model.canStartPreview,
                       model.exportedURL == nil, model.exportError == nil {
                        hint
                            .position(x: rect.midX, y: rect.maxY - 34)
                    }
                    // The frame's own position (it lags the window while it moves).
                    Label("Original · \(DisplayFormat.timecode(model.stageFrameSeconds ?? model.previewStart))",
                          systemImage: "film")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                        .fixedSize()
                        .position(x: rect.minX + 92, y: rect.minY + 26)
                        .accessibilityHidden(true)
                } else if let error = model.stageError {
                    notice(error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .accessibilityLabel("Cargando fotograma")
                }
                overlay
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// A friendly nudge towards the next step.
    private var hint: some View {
        Label("Pulsa «Vista previa» para ver \(AppFormat.seconds(model.previewDuration)) con IA y compararlos",
              systemImage: "wand.and.sparkles")
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: Capsule())
            .fixedSize()
    }

    @ViewBuilder private var overlay: some View {
        switch model.previewState {
        case let .rendering(fraction):
            RenderingCard(fraction: fraction, duration: model.previewDuration)
        case let .failed(message):
            VStack(spacing: 12) {
                notice(message, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                Button("Reintentar") { model.renderPreview() }
                    .buttonStyle(.glass)
                    .disabled(!model.canStartPreview)
                    .accessibilityLabel("Reintentar la vista previa")
            }
        default:
            EmptyView()
        }
    }

    private func notice(_ text: String, systemImage: String, tint: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
        .textSelection(.enabled)
    }
}

/// "Preparando la vista previa…" with the render's progress.
private struct RenderingCard: View {
    let fraction: Double
    let duration: Double

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.15), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth, value: fraction)
                Text("\(Int((fraction * 100).rounded(.down))) %")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .frame(width: 74, height: 74)
            VStack(spacing: 4) {
                Text("Preparando la vista previa")
                    .font(.headline)
                Text("Procesando \(AppFormat.seconds(duration)) con los ajustes elegidos…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Progreso de la vista previa")
        .accessibilityValue("\(Int((fraction * 100).rounded(.down))) %")
    }
}

/// The dark backdrop behind everything: a soft glow taken from the current
/// frame (or a quiet gradient without one), so the glass panels have colour
/// to refract. Decorative only; with *Reducir transparencia* it is a plain
/// dark gradient.
struct StageBackdrop: View {
    let frame: CGImage?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.04, blue: 0.055)
            RadialGradient(colors: [Color.indigo.opacity(0.42), .clear],
                           center: UnitPoint(x: 0.15, y: 0.1), startRadius: 0, endRadius: 760)
            RadialGradient(colors: [Color.teal.opacity(0.22), .clear],
                           center: UnitPoint(x: 0.95, y: 0.95), startRadius: 0, endRadius: 700)
            if let frame, !reduceTransparency {
                GeometryReader { geo in
                    Image(decorative: frame, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 80, opaque: true)
                        .saturation(1.2)
                        .opacity(0.32)
                        .clipped()
                }
                .transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.smooth(duration: 0.6), value: frame.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
    }
}

extension PreviewState {
    var isReady: Bool {
        if case .ready = self { true } else { false }
    }

    var failure: String? {
        if case let .failed(message) = self { message } else { nil }
    }
}
