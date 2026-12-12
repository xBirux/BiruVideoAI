import SwiftUI
import UpscaleCore

/// Top glass bar: the file name, chips for its resolution, fps, duration and
/// audio, warning chips (interlaced, HDR, MKV) and "Cambiar".
struct InfoBar: View {
    let model: AppModel

    var body: some View {
        if let input = model.input {
            HStack(spacing: 10) {
                Image(systemName: "film")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(input.url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                    .help(input.url.path(percentEncoded: false))
                    .accessibilityLabel("Vídeo: \(input.url.lastPathComponent)")
                ViewThatFits(in: .horizontal) {
                    chips(for: input, compact: false)
                    chips(for: input, compact: true)
                    warningChips(for: input)
                }
                Spacer(minLength: 8)
                if model.isOpening {
                    ProgressView().controlSize(.small).accessibilityLabel("Abriendo vídeo")
                }
                Button {
                    model.chooseAndOpen()
                } label: {
                    Label("Cambiar", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.glass)
                .disabled(model.isExporting)
                .help("Abrir otro vídeo (⌘O)")
                .accessibilityLabel("Cambiar de vídeo")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 50)
            .glassEffect(.regular, in: Capsule())
        }
    }

    private func chips(for input: InputInfo, compact: Bool) -> some View {
        HStack(spacing: 6) {
            Chip(text: DisplayFormat.dimensions(input.displayWidth, input.displayHeight, transform: input.transform),
                 systemImage: compact ? nil : "aspectratio",
                 accessibility: "Resolución")
            Chip(text: "\(DisplayFormat.fps(input.fps)) fps", systemImage: compact ? nil : "speedometer",
                 accessibility: "Fotogramas por segundo")
            Chip(text: DisplayFormat.clock(input.duration.seconds), systemImage: compact ? nil : "clock",
                 accessibility: "Duración")
            Chip(text: audioText(input), systemImage: compact ? nil : (input.hasAudio ? "speaker.wave.2" : "speaker.slash"),
                 accessibility: "Audio")
            warningChips(for: input)
        }
    }

    @ViewBuilder private func warningChips(for input: InputInfo) -> some View {
        HStack(spacing: 6) {
            if input.isInterlaced {
                Chip(text: "Entrelazado", systemImage: "exclamationmark.triangle.fill", tint: .orange,
                     help: "El vídeo es entrelazado; el resultado puede mostrar líneas en forma de peine.",
                     accessibility: "Aviso")
            }
            if input.isHDR {
                Chip(text: "HDR → SDR", systemImage: "exclamationmark.triangle.fill", tint: .orange,
                     help: "El vídeo es HDR; se procesará y exportará en SDR.", accessibility: "Aviso")
            }
            if input.url.pathExtension.lowercased() == "mkv" {
                Chip(text: "MKV", systemImage: "exclamationmark.triangle.fill", tint: .orange,
                     help: "Archivo MKV: se exportará como MP4 y alguna pista podría omitirse.",
                     accessibility: "Aviso")
            }
        }
    }

    private func audioText(_ input: InputInfo) -> String {
        switch input.audioTrackCount {
        case 0: "Sin audio"
        case 1: "Audio"
        default: "\(input.audioTrackCount) pistas de audio"
        }
    }
}

/// A small capsule label.
struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color?
    var help: String?
    var accessibility: String

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
            }
            Text(text)
                .monospacedDigit()
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background((tint ?? .primary).opacity(tint == nil ? 0.08 : 0.16), in: Capsule())
        .fixedSize()
        .help(help ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(accessibility): \(text)")
        .accessibilityHint(help ?? "")
    }
}
