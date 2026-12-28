import Foundation
import Testing
@testable import VeszBuszCore

/// 2026-12-25 is a Friday; Budapest is an hour ahead of UTC.
@Suite struct ScheduledTimingTests {
    private let evening = Date(timeIntervalSince1970: 1_798_228_800) // 2026-12-25 21:00

    private func day(hours: Double) -> String? {
        ScheduledTiming(departure: evening.addingTimeInterval(hours * 3_600), now: evening).otherDay
    }

    @Test func todayNeedsNoWord() {
        #expect(day(hours: 0.5) == nil)
        #expect(day(hours: 2) == nil)
    }

    @Test func tomorrowAndLaterAreNamed() {
        #expect(day(hours: 8) == "holnap")
        #expect(day(hours: 32) == Budapest.weekdays[Budapest.weekdayIndex(evening.addingTimeInterval(32 * 3_600))])
    }

    @Test func soonAfterMidnightIsStillACountdown() {
        let late = evening.addingTimeInterval(2.75 * 3_600)
        #expect(ScheduledTiming(departure: late.addingTimeInterval(1_800), now: late).otherDay == nil)
    }
}
