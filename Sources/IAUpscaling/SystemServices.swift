import AppKit
import UniformTypeIdentifiers
import UserNotifications

/// Open and save panels.
@MainActor
enum Panels {
    static func chooseVideo() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Elige un vídeo para reescalar"
        panel.prompt = "Abrir"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Defaults to "<original name>_IA.mp4" next to the original.
    static func chooseDestination(for input: URL) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.nameFieldStringValue = input.deletingPathExtension().lastPathComponent + "_IA.mp4"
        panel.directoryURL = input.deletingLastPathComponent()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Exportar"
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// System notifications. Only used from a real `.app` bundle
/// (`UNUserNotificationCenter` traps in a bare executable); failures and a
/// denied authorisation are ignored.
enum Notifier {
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    static func requestAuthorization() async {
        guard isAvailable else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func postExportFinished(_ url: URL) async {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = "Exportación terminada"
        content.body = url.lastPathComponent
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
