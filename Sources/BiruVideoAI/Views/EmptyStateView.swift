import SwiftUI
import UpscaleCore

/// No video yet: one large glass card. Clicking it opens a file; dropping a
/// file anywhere on the window opens it too.
struct EmptyStateView: View {
    let model: AppModel
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(isTargeted ? 0.35 : 0.18))
                    .frame(width: 104, height: 104)
                Image(systemName: isTargeted ? "arrow.down.circle.fill" : "film.stack")
                    .font(.system(size: 46, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(spacing: 8) {
                Text(isTargeted ? "Suelta el vídeo aquí" : "Arrastra un vídeo o haz clic")
                    .font(.largeTitle.weight(.semibold))
                Text("La IA lo amplía con más detalle y, si quieres, lo hace más fluido.\nAntes de exportar, compara 20 segundos con el original.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.isOpening {
                ProgressView("Abriendo…")
                    .controlSize(.regular)
            } else {
                Button {
                    model.chooseAndOpen()
                } label: {
                    Label("Elegir vídeo…", systemImage: "folder")
                        .font(.title3.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Elegir un vídeo")
            }
            if let error = model.inputError {
                Label {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .textSelection(.enabled)
            }
            Label("MP4, MOV y M4V · Todo se procesa en este Mac, sin subir nada", systemImage: "lock.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 56)
        .padding(.vertical, 46)
        .frame(maxWidth: 640)
        .contentShape(RoundedRectangle(cornerRadius: 36))
        .onTapGesture { if !model.isOpening { model.chooseAndOpen() } }
        .glassEffect(isTargeted ? .regular.tint(.accentColor.opacity(0.3)) : .regular,
                     in: RoundedRectangle(cornerRadius: 36))
        .scaleEffect(isTargeted ? 1.02 : 1)
        .animation(.smooth(duration: 0.25), value: isTargeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zona para soltar un vídeo")
        .padding(40)
    }
}
