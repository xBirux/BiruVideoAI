import SwiftUI
import UpscaleCore

@main
struct IAUpscalingApp: App {
    init() {
        // Hidden diagnostic: print where each model is resolved from, then exit
        // before any UI starts.
        if CommandLine.arguments.contains("--check-models") {
            Self.checkModels()
        }
    }

    var body: some Scene {
        WindowGroup {
            Text("IAUpscaling")
                .frame(minWidth: 400, minHeight: 300)
        }
    }

    private static func checkModels() -> Never {
        var failed = false
        for model in UpscaleModel.allCases {
            do {
                print("\(model.fileName): \(try ModelCatalog.url(for: model).path(percentEncoded: false))")
            } catch {
                print("\(model.fileName): ERROR \(error)")
                failed = true
            }
        }
        exit(failed ? 1 : 0)
    }
}
