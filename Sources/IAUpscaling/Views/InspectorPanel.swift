import SwiftUI
import UpscaleCore

/// Model family shown in "Estilo"; *Vídeo real* adds the denoise level.
enum ModelFamily: Hashable, CaseIterable {
    case anime, animeSoft, real

    init(_ model: UpscaleModel) {
        switch model {
        case .anime: self = .anime
        case .animeSoft: self = .animeSoft
        case .generalLow, .generalMedium, .generalHigh: self = .real
        }
    }

    var title: String {
        switch self {
        case .anime: "Anime"
        case .animeSoft: "Anime suave"
        case .real: "Vídeo real"
        }
    }

    var subtitle: String {
        switch self {
        case .anime: "Líneas limpias y máxima nitidez."
        case .animeSoft: "Con grano o ruido; acabado natural."
        case .real: "Películas, series y vídeos de cámara."
        }
    }

    var systemImage: String {
        switch self {
        case .anime: "paintbrush.pointed"
        case .animeSoft: "cloud"
        case .real: "camera"
        }
    }
}

/// Right column: plain-language cards for the settings. Disabled while
/// exporting; plan errors show inside the card they belong to.
struct InspectorPanel: View {
    @Bindable var model: AppModel
    /// Last denoise level chosen for *Vídeo real*, restored when switching back.
    @State private var realModel: UpscaleModel = .generalMedium
    @State private var showsAdvanced = false

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: Layout.gap) {
                VStack(spacing: 10) {
                    styleCard
                    sizeCard
                    smoothnessCard
                    advancedCard
                }
            }
        }
        .scrollIndicators(.automatic)
        .scrollContentBackground(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: Layout.cardRadius))
        .disabled(model.isExporting)
        .onChange(of: model.settings.model) { _, new in
            if ModelFamily(new) == .real { realModel = new }
        }
    }

    // MARK: Estilo

    private var styleCard: some View {
        SettingsCard(title: "Estilo", systemImage: "paintpalette",
                     subtitle: "Elige según el tipo de vídeo.") {
            VStack(spacing: 6) {
                ForEach(ModelFamily.allCases, id: \.self) { family in
                    OptionRow(title: family.title, subtitle: family.subtitle, systemImage: family.systemImage,
                              isSelected: ModelFamily(model.settings.model) == family) {
                        select(family)
                    }
                }
                if ModelFamily(model.settings.model) == .real {
                    HStack {
                        Text("Reducir ruido")
                            .font(.callout)
                            .fixedSize()
                        Spacer(minLength: 8)
                        Picker("Reducción de ruido", selection: $model.settings.model) {
                            Text("Baja").tag(UpscaleModel.generalLow)
                            Text("Media").tag(UpscaleModel.generalMedium)
                            Text("Alta").tag(UpscaleModel.generalHigh)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("Reducción de ruido")
                    }
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.smooth(duration: 0.25), value: ModelFamily(model.settings.model))
        }
    }

    private func select(_ family: ModelFamily) {
        model.settings.model = switch family {
        case .anime: .anime
        case .animeSoft: .animeSoft
        case .real: realModel
        }
    }

    // MARK: Tamaño

    private var sizeCard: some View {
        SettingsCard(title: "Tamaño", systemImage: "arrow.up.left.and.arrow.down.right",
                     subtitle: "Cuánto se amplía la imagen.", value: finalSize) {
            VStack(alignment: .leading, spacing: 8) {
                SegmentedControl(segments: [
                    .init(value: ScaleOption.x2, title: "2×"),
                    .init(value: ScaleOption.x4, title: "4×"),
                    .init(value: ScaleOption.off, title: "Original"),
                ], selection: $model.settings.scale, accessibilityLabel: "Tamaño")
                if let error = planError, error == .tooLarge || error == .h264TooLarge {
                    InlineError(text: error.errorDescription ?? "")
                }
            }
        }
    }

    /// "1280×720 → 2560×1440" (display sizes).
    private var finalSize: String? {
        guard let input = model.input else { return nil }
        guard case let .success(plan)? = model.plan else { return "—" }
        return DisplayFormat.dimensions(plan.displayWidth, plan.displayHeight, transform: input.transform)
    }

    // MARK: Fluidez

    private var smoothnessCard: some View {
        SettingsCard(title: "Fluidez", systemImage: "wind",
                     subtitle: "Movimiento más suave.",
                     value: finalFPS) {
            VStack(alignment: .leading, spacing: 8) {
                SegmentedControl(segments: frameSegments, selection: $model.settings.frameRate,
                                 accessibilityLabel: "Fluidez")
                if planError == .frameRateNotHigher {
                    InlineError(text: PlanError.frameRateNotHigher.errorDescription ?? "")
                }
            }
        }
    }

    private var finalFPS: String? {
        guard model.input != nil else { return nil }
        guard case let .success(plan)? = model.plan, plan.frameDuration.seconds > 0 else { return "—" }
        return "\(DisplayFormat.fps(1 / plan.frameDuration.seconds)) fps"
    }

    private var frameSegments: [SegmentedControl<FrameRateTarget>.Segment] {
        let fps = model.input?.fps
        func segment(_ target: FrameRateTarget, _ title: String) -> SegmentedControl<FrameRateTarget>.Segment {
            let enabled = fps.map { target.outputRate(source: $0) != nil } ?? true
            return .init(value: target, title: title, isEnabled: enabled,
                         help: enabled ? nil : "El vídeo ya tiene esa tasa de fotogramas o más.")
        }
        return [
            .init(value: .original, title: "Original"),
            segment(.double, "×2"),
            segment(.fps60, "60"),
            segment(.fps120, "120"),
        ]
    }

    // MARK: Avanzado

    private var advancedCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.smooth(duration: 0.25)) { showsAdvanced.toggle() }
            } label: {
                HStack(spacing: 10) {
                    CardIcon(systemImage: "slider.horizontal.3")
                    Text("Avanzado")
                        .font(.headline)
                    Spacer()
                    Text(advancedSummary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Avanzado")
            .accessibilityValue(showsAdvanced ? "Desplegado" : "Plegado")
            .accessibilityHint("Códec, calidad y detección de repetidos")

            if showsAdvanced {
                VStack(alignment: .leading, spacing: 12) {
                    labeledRow("Códec") {
                        Picker("Códec", selection: $model.settings.codec) {
                            Text("HEVC").tag(Codec.hevc)
                            Text("H.264").tag(Codec.h264)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .help("HEVC ocupa menos; H.264 es más compatible con equipos antiguos.")
                        .accessibilityLabel("Códec")
                    }
                    labeledRow("Calidad") {
                        Picker("Calidad", selection: $model.settings.quality) {
                            Text("Media").tag(Quality.medium)
                            Text("Alta").tag(Quality.high)
                            Text("Máxima").tag(Quality.max)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("Calidad")
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Detectar fotogramas repetidos", isOn: $model.settings.dedupe)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityLabel("Detectar fotogramas repetidos")
                        Text("Ideal para anime: no repite el trabajo en dibujos que se mantienen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 14)
                .transition(.opacity)
            }
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Layout.cardRadius))
    }

    private var advancedSummary: String {
        let codec = model.settings.codec == .hevc ? "HEVC" : "H.264"
        let quality = switch model.settings.quality {
        case .medium: "Media"
        case .high: "Alta"
        case .max: "Máxima"
        }
        return "\(codec) · \(quality)"
    }

    private func labeledRow(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            control()
        }
    }

    private var planError: PlanError? {
        if case let .failure(error)? = model.plan { error } else { nil }
    }
}

// MARK: - Building blocks

/// A glass card: icon, title, optional value on the right, a one-line
/// explanation, then its controls.
struct SettingsCard<Content: View>: View {
    let title: String
    let systemImage: String
    let subtitle: String
    var value: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                CardIcon(systemImage: systemImage)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if let value {
                    Text(value)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .contentTransition(.numericText())
                        .accessibilityLabel("Resultado: \(value)")
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Layout.cardRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct CardIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 28, height: 28)
            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// One selectable option with a title and a one-line description.
private struct OptionRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.body.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A plan error shown inside its card.
struct InlineError: View {
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }
}
