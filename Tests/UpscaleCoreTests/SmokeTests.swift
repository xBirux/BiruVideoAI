import Testing
@testable import UpscaleCore

@Suite struct SmokeTests {
    @Test func versionIsSet() {
        #expect(UpscaleCore.version == "0.1.0")
    }
}
