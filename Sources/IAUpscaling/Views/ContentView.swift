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

/// Before/after comparison plus the time slider and "Generar vista".
private struct PreviewSection: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            BeforeAfterView(before: model.before, after: model.after, isBusy: model.isPreviewing,
                            hasInput: model.input != nil)
            Divider()
            timeline
        }
        // Debounced: load the original frame once the slider rests.
        .task(id: model.previewTime) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await model.loadBeforeFrame()
        }
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Slider(value: $model.previewTime, in: 0...max(model.input?.duration.seconds ?? 0, 0.01))
                    .disabled(model.input == nil || model.isExporting)
                    .accessibilityLabel("Posición de la vista previa")
                Text(DisplayFormat.timecode(model.previewTime))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 64, alignment: .trailing)
                Button {
                    Task { await model.generatePreview() }
                } label: {
                    HStack(spacing: 6) {
                        if model.isPreviewing { ProgressView().controlSize(.small) }
                        Text("Generar vista")
                    }
                }
                .disabled(!model.canPreview)
            }
            if let error = model.previewError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else if model.input != nil, model.settings.scale == .off {
                Label("Con Escala «No» no hay reescalado que mostrar; la vista previa no incluye la interpolación.",
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
