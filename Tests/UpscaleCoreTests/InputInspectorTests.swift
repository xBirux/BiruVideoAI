import CoreMedia
import Foundation
import Testing
@testable import UpscaleCore

@Suite struct InputInspectorTests {
    @Test func inspectsSyntheticVideo() async throws {
        let url = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let info = try await InputInspector.inspect(url)
        #expect(info.width == 320 && info.height == 180)
        #expect(abs(info.fps - 24) < 0.5)
        #expect(abs(info.frameDuration.seconds - 1.0 / 24) < 0.002)
        #expect(abs(info.duration.seconds - 2) < 0.1)
        #expect(!info.hasAudio && info.audioTrackCount == 0)
        #expect(!info.isHDR && !info.isInterlaced)
        #expect(info.transform == .identity)
        #expect(info.url == url)
    }

    @Test func rejectsNonVideo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try "hola".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: InputError.unreadable) { try await InputInspector.inspect(url) }
    }

    @Test func messages() {
        #expect(InputError.unreadable.errorDescription
            == "Este formato no lo puede leer macOS. Conviértelo a MP4 sin pérdida (remux) y vuelve a intentarlo.")
        #expect(InputError.noVideo.errorDescription == "El archivo no contiene pista de vídeo.")
    }
}
