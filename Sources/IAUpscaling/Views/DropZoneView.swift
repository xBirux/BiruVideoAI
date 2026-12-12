import SwiftUI
import UpscaleCore

/// Header: drop target / "Abrir…", the open file's info line, warnings and
/// open errors. The whole window accepts drops; this view shows the highlight.
struct DropZoneView: View {
    let model: AppModel
    let isTargeted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: model.input == nil ? "film.stack" : "film")
                    .font(.title2)
                    .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                    .frame(width: 28)
                summary
                Spacer(minLength: 12)
                if model.isOpening { ProgressView().controlSize(.small) }
                Button("Abrir…") { model.chooseAndOpen() }
                    .disabled(model.isExporting)
            }
            if let error = model.inputError {
                Label(error, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            ForEach(model.input?.warnings ?? [], id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: model.input == nil ? [5, 4] : []))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary.opacity(model.input == nil ? 0.5 : 0.2))
                .background(isTargeted ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(12)
        .animation(.easeOut(duration: 0.15), value: isTargeted)
    }

    @ViewBuilder
    private var summary: some View {
        if let input = model.input {
            VStack(alignment: .leading, spacing: 2) {
                Text(input.url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(DisplayFormat.inputLine(input))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .help(input.url.path(percentEncoded: false))
        } else {
            Text("Arrastra un vídeo aquí o pulsa Abrir…")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
    }
}
