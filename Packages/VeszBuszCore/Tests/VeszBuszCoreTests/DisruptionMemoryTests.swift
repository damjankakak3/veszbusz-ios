import Foundation
import Testing
@testable import VeszBuszCore

struct DisruptionMemoryTests {
    private let now = Date(epochMs: 1_790_000_000_000)

    @Test func theFirstAnswerOfAStopOnlyLearns() {
        var memory = DisruptionMemory()
        #expect(memory.round(["A"], size: 6, now: now) == ["A"])
        #expect(memory.news(at: "A", ["old"], now: now).isEmpty)
        #expect(memory.news(at: "A", ["old", "new"], now: now) == ["new"])
        #expect(memory.news(at: "A", ["old", "new"], now: now).isEmpty)
    }

    @Test func aNewFavouriteDoesNotTellWhatWasThereBefore() {
        var memory = DisruptionMemory()
        _ = memory.news(at: "A", [], now: now)
        // The one that may tell goes first, or its news would be taken for old.
        #expect(memory.round(["B", "A"], size: 6, now: now) == ["A", "B"])
        #expect(memory.news(at: "A", ["both"], now: now) == ["both"])
        #expect(memory.news(at: "B", ["both", "long there"], now: now).isEmpty)
    }

    @Test func whatIsAwayOverNightIsNotNewInTheMorning() {
        var memory = DisruptionMemory()
        _ = memory.news(at: "A", ["day line"], now: now)
        _ = memory.news(at: "A", [], now: now.addingTimeInterval(6 * 3_600))
        _ = memory.round(["A"], size: 6, now: now.addingTimeInterval(12 * 3_600))
        #expect(memory.news(at: "A", ["day line"], now: now.addingTimeInterval(12 * 3_600)).isEmpty)
        let later = now.addingTimeInterval(30 * 86_400)
        _ = memory.round(["A"], size: 6, now: later)
        #expect(memory.news(at: "A", ["day line"], now: later) == ["day line"])
    }

    @Test func everyFavouriteGetsItsTurn() {
        var memory = DisruptionMemory()
        let stops = (1...8).map { "S\($0)" }
        let first = memory.round(stops, size: 6, now: now), second = memory.round(stops, size: 6, now: now)
        #expect(first == ["S1", "S2", "S3", "S4", "S5", "S6"])
        #expect(second == ["S7", "S8", "S1", "S2", "S3", "S4"])
    }

    @Test func aStopTakenOffAndAddedAgainStartsOver() {
        var memory = DisruptionMemory()
        _ = memory.news(at: "A", [], now: now)
        _ = memory.round(["B"], size: 6, now: now)
        #expect(memory.news(at: "A", ["meanwhile"], now: now).isEmpty)
    }

    @Test func nightIsFromTenToSix() throws {
        func at(_ hour: Int) throws -> Date { try #require(Budapest.calendar.date(bySettingHour: hour, minute: 30, second: 0, of: now)) }
        #expect(DisruptionMemory.isNight(try at(22)))
        #expect(DisruptionMemory.isNight(try at(5)))
        #expect(!DisruptionMemory.isNight(try at(6)))
        #expect(!DisruptionMemory.isNight(try at(21)))
    }
}
