import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct JourneyFormatTests {
    @Test func minutesCompact() {
        #expect(JourneyFormat.minutesCompact(0) == "0 p")
        #expect(JourneyFormat.minutesCompact(45) == "45 p")
        #expect(JourneyFormat.minutesCompact(60) == "1 ó")
        #expect(JourneyFormat.minutesCompact(96) == "1 ó 36 p")
        #expect(JourneyFormat.minutes(45) == "45 perc")
        #expect(JourneyFormat.minutes(75) == "1 óra 15 perc")
    }
    @Test func distanceKmUsesDecimalCommaUnderTenKm() {
        #expect(JourneyFormat.distanceKm(420.0) == "0,4")
        #expect(JourneyFormat.distanceKm(9_940.0) == "9,9")
        #expect(JourneyFormat.distanceKm(10_020.0) == "10")
        #expect(JourneyFormat.distanceKm(45_600.0) == "46")
    }
    @Test func clockIsBudapestLocal() {
        // 13:29 UTC in September = 15:29 Budapest (CEST)
        #expect(JourneyFormat.clock(date("2026-09-25T13:29:10Z")) == "15:29")
    }
}
