import AppKit
import SwiftUI
import UpscaleCore
import UserNotifications

@main
struct IAUpscalingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Hidden diagnostics: run before any UI starts, then exit.
        let args = CommandLine.arguments
        if args.contains("--check-models") {
            SelfTest.checkModels()
        }
        if let i = args.firstIndex(of: "--selftest-export") {
            SelfTest.export(Array(args[(i + 1)...]))
        }
        if let i = args.firstIndex(of: "--selftest-preview") {
            SelfTest.preview(Array(args[(i + 1)...]))
        }
    }

    var body: some Scene {
        Window(AppIdentity.name, id: "main") {
            ContentView(model: appDelegate.model)
                .uiDemoEnvironment(UIDemo.current)
        }
        // Video-first: the stage runs under the (hidden) title bar.
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Abrir…") { appDelegate.model.chooseAndOpen() }
                    .keyboardShortcut("o")
                    .disabled(appDelegate.model.isExporting)
                Button(appDelegate.model.previewTitle) { appDelegate.model.renderPreview() }
                    .keyboardShortcut("r")
                    .disabled(!appDelegate.model.canStartPreview)
                Button("Exportar…") { appDelegate.model.chooseDestinationAndExport() }
                    .keyboardShortcut("e")
                    .disabled(!appDelegate.model.canExport)
            }
        }
    }
}

/// Owns the model so files opened from Finder or the Dock before the window
/// exists still reach it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = UIDemo.current?.makeModel() ?? AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let demo = UIDemo.current {
            Task { await demo.run(model) }
            return
        }
        if Notifier.isAvailable { UNUserNotificationCenter.current().delegate = self }
        // Leftovers of a previous run that did not quit cleanly.
        model.previewFiles.clear()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard UIDemo.current == nil, let url = urls.first else { return }
        Task { await model.open(url) }
    }

    /// Closing the only window quits, through the confirmation below when an
    /// export is running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting mid-export cancels it first, so no `.partial` file is left behind.
    /// Every quit stops a running preview render and empties the preview temp
    /// directory before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.isExporting {
            let alert = NSAlert()
            alert.messageText = "Hay una exportación en curso"
            alert.informativeText = "Si sales ahora, se cancelará y se descartará el archivo a medias."
            alert.addButton(withTitle: "Seguir exportando")
            alert.addButton(withTitle: "Cancelar y salir")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            model.cancel()
        }
        Task {
            await model.waitForExport()
            await model.discardPreviews()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Show the "finished" banner even while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
