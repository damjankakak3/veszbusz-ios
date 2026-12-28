import Foundation
import Testing
@testable import VeszBuszCore

/// The rows of a routine in the list.
@Suite struct RoutineWayTests {
    private let blue = "009EE3"

    private func stop(_ name: String) -> PresetStopRef { PresetStopRef(stopId: "BKK_\(name)", name: name) }

    private func ride(_ from: String, _ to: String, _ lines: [(String, String)]) -> LegSpec {
        LegSpec(boardStop: stop(from), alightStop: stop(to), routes: lines.map { PresetRouteRef(shortName: $0.0, routeId: "BKK_\($0.0)", color: $0.1) })
    }

    private func routine(_ ways: [[LegSpec]]) -> CommutePreset {
        CommutePreset(id: "r", name: "Reptér", startStop: ways[0][0].boardStop, legs: PresetTree.build(ways))
    }

    @Test func everyWayHasItsRowEvenWhenTheyStartTheSame() {
        let ways = routine([
            [ride("A", "B", [("105", blue)]), ride("B", "C", [("200E", blue)])],
            [ride("A", "B", [("105", blue)]), ride("B", "D", [("M3", "0066B3")])],
            [ride("A", "C", [("100E", "000000")])],
        ]).ways
        #expect(ways.map { $0.rides.map { $0.map { $0.label() } } } == [[["105"], ["200E"]], [["105"], ["M3"]], [["100E"]]])
        #expect(ways.map(\.destination) == ["C", "D", "C"])
    }

    @Test func linesOfOneColourShareABadgeInOrder() {
        let ways = routine([[ride("A", "B", [("133E", blue), ("M4", "00A650"), ("7", "#009ee3"), ("7", blue), ("110", blue)])]]).ways
        #expect(ways[0].rides[0].map(\.names) == [["7", "110", "133E"], ["M4"]])
        #expect(ways[0].rides[0].map(\.color) == ["#009EE3", "#00A650"])
        #expect(ways[0].spoken == "7 vagy 110 vagy 133E vagy M4")
    }

    @Test func aWholeStreetOfBusesIsCutShort() {
        func label(_ count: Int) -> String { RoutineWay.Lines(names: (1...count).map(String.init), color: blue).label() }
        #expect(label(4) == "1/2/3/4")
        #expect(label(5) == "1/2/3 +2")
        #expect(label(10) == "1/2/3 +7")
    }

    @Test func waysThatWouldLookTheSameAreOneRow() {
        let ways = routine([
            [ride("A", "B", [("7", blue)]), ride("B", "D", [("M4", "00A650")])],
            [ride("A", "C", [("7", blue)]), ride("C", "D", [("M4", "00A650")])],
        ]).ways
        #expect(ways.count == 1)
        #expect(ways[0].spoken == "7, majd M4")
        // Whichever 7 comes first is its next one.
        #expect(ways[0].firstLegs == ["l0", "l1"])
    }

    @Test func aDestinationSharedByAllIsSaidOnce() {
        func common(_ ends: String...) -> String? {
            routine(ends.enumerated().map { [ride("A", $0.element, [("\($0.offset + 1)", blue)])] }).commonDestination
        }
        #expect(common("Kálvin tér M", "Kálvin tér") == "Kálvin tér M")
        #expect(common("Margit híd H", "Margit híd M+H", "Margit híd") == "Margit híd H")
        #expect(common("Normafa", "Hűvösvölgy") == nil)
        #expect(common("Normafa") == "Normafa")
    }

    @MainActor @Test func theListShowsEveryWayUntilToldOtherwise() {
        let store = MemoryStore()
        let preferences = Preferences(store)
        #expect(preferences.routineListStyle == .allWays)
        preferences.routineListStyle = .bestWay
        #expect(Preferences(store).routineListStyle == .bestWay)
    }
}
