import SwiftUI
import UpscaleCore

/// Model family shown in the "Modelo" picker; *Vídeo real* adds the denoise level.
private enum ModelFamily: Hashable {
    case anime, animeSoft, real

    init(_ model: UpscaleModel) {
        switch model {
        case .anime: self = .anime
        case .animeSoft: self = .animeSoft
        case .generalLow, .generalMedium, .generalHigh: self = .real
        }
    }
}

/// Reescalado, Fotogramas and Salida rows, plus the live output plan line.
struct SettingsPanel: View {
    @Bindable var model: AppModel
    /// Last denoise level chosen for *Vídeo real*, restored when switching back.
    @State private var realModel: UpscaleModel = .generalMedium

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                rowLabel("Reescalado:")
                HStack(spacing: 20) {
                    Picker("Modelo", selection: family) {
                        Text("Anime").tag(ModelFamily.anime)
                        Text("Anime (suave)").tag(ModelFamily.animeSoft)
                        Text("Vídeo real").tag(ModelFamily.real)
                    }
                    .fixedSize()
                    HStack(spacing: 8) {
                        Text("Escala")
                        SegmentedControl(segments: [
                            .init(value: ScaleOption.x2, title: "2×"),
                            .init(value: ScaleOption.x4, title: "4×"),
                            .init(value: ScaleOption.off, title: "No"),
                        ], selection: $model.settings.scale, accessibilityLabel: "Escala")
                        .fixedSize()
                    }
                }
            }
            if ModelFamily(model.settings.model) == .real {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Picker("Reducción de ruido", selection: $model.settings.model) {
                        Text("Baja").tag(UpscaleModel.generalLow)
                        Text("Media").tag(UpscaleModel.generalMedium)
                        Text("Alta").tag(UpscaleModel.generalHigh)
                    }
                    .fixedSize()
                }
            }
            GridRow {
                rowLabel("Fotogramas:")
                SegmentedControl(segments: frameSegments, selection: $model.settings.frameRate,
                                 accessibilityLabel: "Fotogramas")
                    .fixedSize()
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Toggle("Detectar fotogramas repetidos (anime)", isOn: $model.settings.dedupe)
                    .help("Los fotogramas repetidos no se reescalan otra vez, y al generar fotogramas se interpola entre dibujos distintos.")
            }
            GridRow {
                rowLabel("Salida:")
                HStack(spacing: 20) {
                    Picker("Códec", selection: $model.settings.codec) {
                        Text("HEVC").tag(Codec.hevc)
                        Text("H.264").tag(Codec.h264)
                    }
                    .fixedSize()
                    Picker("Calidad", selection: $model.settings.quality) {
                        Text("Media").tag(Quality.medium)
                        Text("Alta").tag(Quality.high)
                        Text("Máxima").tag(Quality.max)
                    }
                    .fixedSize()
                }
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                planLine
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.settings.model) { _, new in
            if ModelFamily(new) == .real { realModel = new }
        }
    }

    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .fontWeight(.medium)
            .gridColumnAlignment(.trailing)
    }

    private var family: Binding<ModelFamily> {
        Binding {
            ModelFamily(model.settings.model)
        } set: { family in
            model.settings.model = switch family {
            case .anime: .anime
            case .animeSoft: .animeSoft
            case .real: realModel
            }
        }
    }

    private var frameSegments: [SegmentedControl<FrameRateTarget>.Segment] {
        let fps = model.input?.fps
        func segment(_ target: FrameRateTarget, _ title: String) -> SegmentedControl<FrameRateTarget>.Segment {
            let enabled = fps.map { target.outputRate(source: $0) != nil } ?? true
            return .init(value: target, title: title, isEnabled: enabled,
                         help: enabled ? nil : "El vídeo ya tiene esa tasa de fotogramas o más.")
        }
        return [
            .init(value: .original, title: "Desactivado"),
            segment(.double, "×2"),
            segment(.fps60, "60 fps"),
            segment(.fps120, "120 fps"),
        ]
    }

    @ViewBuilder
    private var planLine: some View {
        switch model.plan {
        case nil:
            Text("Abre un vídeo para ver la resolución y el tamaño de la salida.")
                .foregroundStyle(.secondary)
        case .success(let plan)?:
            Text(DisplayFormat.planLine(plan, transform: model.input?.transform ?? .identity))
                .font(.body.weight(.medium))
                .monospacedDigit()
        case .failure(let error)?:
            Label(error.errorDescription ?? "Ajustes no válidos.", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
