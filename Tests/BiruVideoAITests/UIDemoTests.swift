import Foundation
import Testing
@testable import BiruVideoAI

@Suite struct UIDemoTests {
    /// A file URL keeps AppKit from treating the argument as a document to
    /// open at launch (which suppresses the main window), so the demo accepts it.
    @Test func parsesFileURLVideo() throws {
        let demo = try #require(UIDemo.parse(["app", "--ui-demo", "file:///tmp/a%20b.mp4", "ready"]))
        #expect(demo.video.path == "/tmp/a b.mp4")
        #expect(demo.state == .ready)
    }

    @Test func parsesPreviewStart() throws {
        let demo = try #require(UIDemo.parse(["app", "--ui-demo", "/tmp/clip.mp4", "ready", "--start", "13.5"]))
        #expect(demo.previewStart == 13.5)
        #expect(UIDemo.parse(["app", "--ui-demo", "/tmp/clip.mp4"])?.previewStart == nil)
    }

    @Test func parsesPlainPathVideo() throws {
        let demo = try #require(UIDemo.parse(["app", "--ui-demo", "/tmp/clip.mp4"]))
        #expect(demo.video.path == "/tmp/clip.mp4")
        #expect(demo.state == .loaded)
    }
}
