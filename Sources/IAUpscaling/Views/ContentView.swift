import SwiftUI
import UpscaleCore

/// Shared measurements of the window's layout.
enum Layout {
    /// Gap between panels and from the window edges.
    static let gap: CGFloat = 14
    static let panelRadius: CGFloat = 22
    static let cardRadius: CGFloat = 20
    static let pictureRadius: CGFloat = 14
    static let inspectorWidth: CGFloat = 320
    /// Room for the traffic lights above the panels (the title bar is hidden).
    static let titleBarHeight: CGFloat = 30
}

/// The window: a dark, video-first stage with floating Liquid Glass panels.
/// Without a video, one large glass drop card. The whole window accepts drops.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        ZStack {
            StageBackdrop(frame: model.input == nil ? nil : model.stageFrame)
                .ignoresSafeArea()
            if model.input == nil {
                EmptyStateView(model: model, isTargeted: isDropTargeted)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                editor
                    .transition(.opacity)
                if isDropTargeted { DropOverlay() }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.input == nil)
        .animation(.smooth(duration: 0.2), value: isDropTargeted)
        .frame(minWidth: 1000, maxWidth: .infinity, minHeight: 680, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.isExporting, let url = urls.first(where: \.isFileURL) else { return false }
            Task { await model.open(url) }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted && !model.isExporting
        }
    }

    /// Info bar on top; stage and timeline on the left; inspector and export
    /// on the right.
    private var editor: some View {
        VStack(spacing: Layout.gap) {
            InfoBar(model: model)
            HStack(alignment: .top, spacing: Layout.gap) {
                VStack(spacing: Layout.gap) {
                    StageView(model: model)
                        .overlay(alignment: .bottomTrailing) {
                            ExportResultCard(model: model)
                                .padding(Layout.gap)
                        }
                    TimelineBar(model: model)
                }
                VStack(spacing: Layout.gap) {
                    InspectorPanel(model: model)
                    ExportPill(model: model)
                }
                .frame(width: Layout.inspectorWidth)
            }
        }
        .padding(.horizontal, Layout.gap)
        .padding(.bottom, Layout.gap)
        .padding(.top, Layout.titleBarHeight)
        .ignoresSafeArea(edges: .top)
    }
}

/// Shown over the editor while a file is dragged over the window.
private struct DropOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Layout.panelRadius)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                .padding(8)
            Label("Suelta para abrir este vídeo", systemImage: "arrow.down.circle.fill")
                .font(.title2.weight(.semibold))
                .padding(.horizontal, 26)
                .padding(.vertical, 16)
                .glassEffect(.regular.tint(.accentColor.opacity(0.35)), in: Capsule())
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
