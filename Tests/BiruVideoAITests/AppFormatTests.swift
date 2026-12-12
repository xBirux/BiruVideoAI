import Testing
@testable import BiruVideoAI

@Suite struct AppFormatTests {
    @Test func exportEstimateIsSecondsThenNearestMinutes() {
        #expect(AppFormat.approximate(.zero) == "1 s")
        #expect(AppFormat.approximate(.milliseconds(400)) == "1 s")
        #expect(AppFormat.approximate(.seconds(40)) == "40 s")
        #expect(AppFormat.approximate(.milliseconds(59_900)) == "59 s")
        #expect(AppFormat.approximate(.seconds(60)) == "1 min")
        #expect(AppFormat.approximate(.seconds(61)) == "1 min")
        #expect(AppFormat.approximate(.seconds(89)) == "1 min")
        #expect(AppFormat.approximate(.seconds(90)) == "2 min")
        #expect(AppFormat.approximate(.seconds(26 * 60 + 10)) == "26 min")
        // 59 min 40 s rounds up to the hour.
        #expect(AppFormat.approximate(.seconds(3580)) == "1 h 00 min")
        #expect(AppFormat.approximate(.seconds(3900)) == "1 h 05 min")
        #expect(AppFormat.approximate(.seconds(2 * 3600 + 29 * 60 + 31)) == "2 h 30 min")
    }

    @Test func secondsUseSpanishDecimals() {
        #expect(AppFormat.seconds(20) == "20 s")
        #expect(AppFormat.seconds(8) == "8 s")
        #expect(AppFormat.seconds(7.5) == "7,5 s")
        #expect(AppFormat.seconds(-1) == "0 s")
    }
}
