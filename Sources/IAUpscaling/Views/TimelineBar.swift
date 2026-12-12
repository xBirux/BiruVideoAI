import SwiftUI
import UpscaleCore

/// Bottom glass bar: the video's timeline with the draggable 20 s preview
/// window, and "Vista previa (20 s)" (progress and "Cancelar" while it renders).
struct TimelineBar: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            title
                            Text("· arrástralo para elegir qué parte probar")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        title
                    }
                    Spacer(minLength: 8)
                    Text("\(DisplayFormat.timecode(model.previewStart)) – "
                         + DisplayFormat.timecode(model.previewStart + model.previewDuration))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                WindowScrubber(model: model)
                    .frame(height: 30)
                    .disabled(model.isExporting || model.previewDuration >= (model.input?.duration.seconds ?? 0))
            }
            previewButton
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Layout.panelRadius))
    }

    private var title: some View {
        Text("Tramo de la vista previa")
            .font(.callout.weight(.semibold))
            .fixedSize()
    }

    @ViewBuilder private var previewButton: some View {
        Group {
            switch model.previewState {
            case let .rendering(fraction):
                Button {
                    model.cancelPreview()
                } label: {
                    HStack(spacing: 8) {
                        ProgressView(value: fraction)
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                        Text("Cancelar")
                    }
                    .frame(minWidth: 150)
                }
                .accessibilityLabel("Cancelar la vista previa")
                .accessibilityValue("\(Int((fraction * 100).rounded(.down))) %")
            case .ready:
                Button {
                    model.cancelPreview()
                } label: {
                    Label("Cerrar comparación", systemImage: "xmark")
                        .frame(minWidth: 150)
                }
                .help("Vuelve al fotograma original")
                .accessibilityLabel("Cerrar la comparación")
            default:
                Button {
                    model.renderPreview()
                } label: {
                    Label(model.previewTitle, systemImage: "play.rectangle.on.rectangle")
                        .frame(minWidth: 150)
                }
                .disabled(!model.canStartPreview)
                .help("Procesa este tramo con los ajustes elegidos para compararlo con el original (⌘R)")
                .accessibilityLabel("Generar \(model.previewTitle.lowercased())")
            }
        }
        .buttonStyle(.glass)
        .controlSize(.extraLarge)
    }
}

extension AppModel {
    /// "Vista previa (20 s)": the button and the menu item.
    var previewTitle: String { "Vista previa (\(AppFormat.seconds(previewDuration)))" }

    /// The "Vista previa" action is offered (button and ⌘R): a preview can be
    /// rendered and none is rendering or open. A ready comparison is closed
    /// with "Cerrar comparación" first, so ⌘R never discards it silently.
    var canStartPreview: Bool {
        guard canRenderPreview else { return false }
        switch previewState {
        case .idle, .failed: return true
        case .rendering, .ready: return false
        }
    }
}

/// The whole video as a track, with the preview window on it. Drag the
/// window (or click the track) to move it; arrow keys move it by 1 s (5 s
/// with ⇧). While rendering, the window fills with the progress.
struct WindowScrubber: View {
    @Bindable var model: AppModel
    @State private var dragOrigin: Double?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var total: Double { max(model.input?.duration.seconds ?? 0, 0) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let scale = total > 0 ? width / total : 0
            let windowWidth = max(model.previewDuration * scale, 22)
            let x = min(model.previewStart * scale, max(width - windowWidth, 0))
            ZStack(alignment: .leading) {
                // Track with a tick every 10 % of the video.
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 8)
                HStack(spacing: 0) {
                    ForEach(1..<10) { _ in
                        Spacer()
                        Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 14)
                    }
                    Spacer()
                }
                // The 20 s window.
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.28))
                    .overlay(alignment: .leading) {
                        if case let .rendering(fraction) = model.previewState {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.accentColor.opacity(0.75))
                                .frame(width: windowWidth * min(max(fraction, 0), 1))
                                .animation(.smooth, value: fraction)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(focused ? Color.white : Color.accentColor, lineWidth: 2)
                    }
                    .overlay {
                        Image(systemName: "line.3.horizontal")
                            .rotationEffect(.degrees(90))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .opacity(windowWidth > 40 ? 1 : 0)
                    }
                    .frame(width: windowWidth, height: 30)
                    .offset(x: x)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard isEnabled, scale > 0 else { return }
                    if dragOrigin == nil {
                        focused = true  // the arrow keys work right after a click
                        let onWindow = value.startLocation.x >= x && value.startLocation.x <= x + windowWidth
                        // A click on the track centres the window there.
                        dragOrigin = onWindow ? model.previewStart
                            : value.startLocation.x / scale - model.previewDuration / 2
                    }
                    model.previewStart = (dragOrigin ?? 0) + value.translation.width / scale
                }
                .onEnded { _ in dragOrigin = nil })
        }
        .opacity(isEnabled ? 1 : 0.5)
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let step: Double = press.modifiers.contains(.shift) ? 5 : 1
            model.previewStart += press.key == .leftArrow ? -step : step
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel("Tramo de la vista previa")
        .accessibilityValue("De \(DisplayFormat.timecode(model.previewStart)) a "
                            + DisplayFormat.timecode(model.previewStart + model.previewDuration))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.previewStart += 1
            case .decrement: model.previewStart -= 1
            @unknown default: break
            }
        }
    }
}
