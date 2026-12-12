import SwiftUI

/// Original and upscaled frame drawn at the same on-screen size (aspect-fit),
/// split by a draggable vertical divider: original on the left, result on the right.
struct BeforeAfterView: View {
    let before: CGImage?
    let after: CGImage?
    let isBusy: Bool
    let hasInput: Bool

    /// Divider position across the image, 0…1.
    @State private var split: CGFloat = 0.5

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let before {
                    let rect = Self.fitRect(for: before, in: geo.size)
                    frame(before, in: rect)
                    if let after {
                        let x = rect.minX + split * rect.width
                        frame(after, in: rect)
                            .mask(alignment: .topLeading) {
                                Rectangle()
                                    .frame(width: max(rect.maxX - x, 0), height: rect.height)
                                    .offset(x: x, y: rect.minY)
                            }
                        dividerLine(at: x, rect: rect)
                        badge("ANTES").position(x: rect.minX + 40, y: rect.minY + 20)
                        badge("DESPUÉS").position(x: rect.maxX - 48, y: rect.minY + 20)
                    } else if !isBusy {
                        hint("Pulsa «Generar vista» para comparar el original con el resultado")
                            .position(x: geo.size.width / 2, y: rect.maxY - 28)
                    }
                } else {
                    placeholder
                }
                if isBusy {
                    ProgressView("Reescalando fotograma…")
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(in: geo.size), including: after != nil ? .all : .subviews)
        }
        .frame(minHeight: 240)
        .clipped()
    }

    private func frame(_ image: CGImage, in rect: CGRect) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }

    private func dividerLine(at x: CGFloat, rect: CGRect) -> some View {
        ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: rect.height)
                .shadow(color: .black.opacity(0.5), radius: 2)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 28, height: 28)
                .background(.white, in: Circle())
                .shadow(color: .black.opacity(0.4), radius: 3)
        }
        .position(x: x, y: rect.midY)
        .accessibilityElement()
        .accessibilityLabel("Divisor antes/después")
        .accessibilityValue("\(Int(split * 100)) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = min(split + 0.05, 1)
            case .decrement: split = max(split - 0.05, 0)
            @unknown default: break
            }
        }
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let before else { return }
                let rect = Self.fitRect(for: before, in: size)
                guard rect.width > 0 else { return }
                split = min(max((value.location.x - rect.minX) / rect.width, 0), 1)
            }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .tracking(0.6)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(.system(size: 40, weight: .light))
            Text(hasInput ? "Cargando fotograma…" : "Abre un vídeo para ver la vista previa")
                .font(.title3)
        }
        .foregroundStyle(.white.opacity(0.45))
    }

    /// Aspect-fit rect of `image` centred in `size`.
    static func fitRect(for image: CGImage, in size: CGSize) -> CGRect {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(size.width / iw, size.height / ih)
        let w = iw * scale, h = ih * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}
