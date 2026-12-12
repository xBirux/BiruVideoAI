import Foundation
import Testing
@testable import IAUpscaling

/// The shipped identity: name, bundle ID, version and temp locations.
@Suite struct AppIdentityTests {
    private static let infoPlist = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/Info.plist")

    private func info() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.infoPlist)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func infoPlistNamesTheAppBiruVideoAI() throws {
        let info = try info()
        #expect(info["CFBundleIdentifier"] as? String == "com.biruvideoai.app")
        #expect(info["CFBundleName"] as? String == "BiruVideoAI")
        #expect(info["CFBundleDisplayName"] as? String == "BiruVideoAI")
        #expect(info["CFBundleExecutable"] as? String == "BiruVideoAI")
        #expect(info["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(info["CFBundleVersion"] as? String == "1")
        #expect((info["NSHumanReadableCopyright"] as? String)?.contains("BiruVideoAI") == true)
    }

    @Test func previewClipsLiveInABiruVideoAIFolder() {
        #expect(PreviewFiles.standard.directory.lastPathComponent == "BiruVideoAIPreview")
    }

    @Test func theWindowIsTitledBiruVideoAI() {
        #expect(AppIdentity.name == "BiruVideoAI")
    }
}
