import SwiftUI
import UpscaleCore

/// "Exportar…", then progress and "Cancelar" while running, then the result.
struct ExportBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Button("Exportar…") { model.chooseDestinationAndExport() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canExport)

            if model.isExporting {
                let progress = model.progress ?? ExportProgress(fraction: 0, framesPerSecond: 0, remaining: nil)
                ProgressView(value: min(max(progress.fraction, 0), 1))
                    .progressViewStyle(.linear)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Progreso de la exportación")
                Text(DisplayFormat.progressLine(progress))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Button("Cancelar") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else if let url = model.exportedURL {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Exportado: \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    ForEach(model.exportWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
                Spacer()
                Button("Mostrar en Finder") { Panels.revealInFinder(url) }
            } else if let error = model.exportError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(minHeight: 64)
        .background(.bar)
    }
}
