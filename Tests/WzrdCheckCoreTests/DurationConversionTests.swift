import Foundation
import Testing
import WzrdCheckCore

@Suite("Duration conversions")
struct DurationConversionTests {

    @Test("Ordinary durations convert exactly")
    func ordinaryValues() {
        #expect(Duration.seconds(1).wholeNanoseconds == 1_000_000_000)
        #expect(Duration.milliseconds(1500).wholeNanoseconds == 1_500_000_000)
        #expect(Duration.seconds(3600).wholeNanoseconds == 3_600_000_000_000)
        #expect(Duration.zero.wholeNanoseconds == 0)
    }

    @Test("Absurdly large durations saturate instead of trapping")
    func saturation() {
        // 9,999,999,999 s (~317 years) would trap a naive Int multiply.
        let huge = Duration.seconds(9_999_999_999)
        #expect(huge.wholeNanoseconds == Int.max)
        // 99,999 hours — the settings cap — must NOT saturate.
        let capped = Duration.seconds(99_999 * 3600)
        #expect(capped.wholeNanoseconds == 99_999 * 3600 * 1_000_000_000)
    }

    @Test("timeInterval matches seconds")
    func timeIntervalConversion() {
        #expect(Duration.seconds(300).timeInterval == 300)
        #expect(abs(Duration.milliseconds(250).timeInterval - 0.25) < 0.0001)
    }
}
