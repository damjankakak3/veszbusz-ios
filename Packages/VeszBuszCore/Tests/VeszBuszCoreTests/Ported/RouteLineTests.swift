import Foundation
import Testing
@testable import VeszBuszCore

private func stop(_ id: String, _ name: String) -> TransitStop {
    TransitStop(id: id, name: name, lat: 0.0, lon: 0.0)
}
private func route() -> TransitRoute {
    TransitRoute(id: "R", shortName: "7")
}

@Suite struct RouteLineTests {
    @Test func pairsPlatformsOfTheSamePlaceAcrossDirections() {
        let forward = [stop("a1", "A"), stop("b1", "B"), stop("c1", "C")]
        let backward = [stop("c2", "C"), stop("b2", "B"), stop("a2", "A")]
        let rows = RouteLineLayout.pairStops(forward: forward, backward: backward)
        #expect(rows.map { "\($0.0?.id ?? "-") \($0.1?.id ?? "-")" } == ["a1 a2", "b1 b2", "c1 c2"])
    }
    @Test func aStopServedOneWayGetsItsOwnRowWithoutShiftingTheRest() {
        let forward = [stop("a1", "A"), stop("x1", "X"), stop("c1", "C")]
        let backward = [stop("c2", "C"), stop("y2", "Y"), stop("a2", "A")]
        let rows = RouteLineLayout.pairStops(forward: forward, backward: backward).map { "\($0.0?.id ?? "-") \($0.1?.id ?? "-")" }
        #expect(rows == ["a1 a2", "x1 -", "- y2", "c1 c2"])
    }
    @Test func longestVariantPerDirectionIsShownAndSwapFlipsTheOrder() {
        let dir0 = RouteStopPattern(headsign: "C", stops: [stop("a1", "A"), stop("b1", "B"), stop("c1", "C")], direction: "0")
        let dir0Short = RouteStopPattern(headsign: "B", stops: [stop("a1", "A"), stop("b1", "B")], direction: "0")
        let dir1 = RouteStopPattern(headsign: "A", stops: [stop("c2", "C"), stop("b2", "B"), stop("a2", "A")], direction: "1")
        let source = RouteLineSource(route: route(), patterns: [dir0Short, dir1, dir0], transfersByStop: ["b1": [TransferLine(shortName: "M2", color: "#E41F18")]])

        let line = RouteLineLayout(source: source, swapped: false)!
        #expect(line.forwardHeadsign == "C")
        #expect(line.backwardHeadsign == "A")
        #expect(line.rows.map { $0.name } == ["A", "B", "C"])
        #expect(line.rows[1].transfers.map { $0.shortName } == ["M2"])
        #expect(line.rows.first!.isTerminus && line.rows.last!.isTerminus && !line.rows[1].isTerminus)

        let swapped = RouteLineLayout(source: source, swapped: true)!
        #expect(swapped.rows.map { $0.name } == ["C", "B", "A"])
        #expect(swapped.rows.first!.forward?.id == "c2")
    }
    /// Both platforms' lines, those of the line's own time of day first.
    @Test(arguments: [("8E", ["108E", "153", "908", "908A"]), ("956", ["908", "908A", "108E", "153"])])
    func nightLinesAndDayLinesStayApart(name: String, expected: [String]) {
        func lines(_ names: String...) -> [TransferLine] { names.map { TransferLine(shortName: $0, color: "#009EE3") } }
        let there = RouteStopPattern(headsign: "B", stops: [stop("a1", "A"), stop("b1", "B")], direction: "0")
        let back = RouteStopPattern(headsign: "A", stops: [stop("b2", "B"), stop("a2", "A")], direction: "1")
        let source = RouteLineSource(
            route: TransitRoute(id: "R", shortName: name), patterns: [there, back],
            transfersByStop: ["a1": lines("108E", "908", "908A"), "a2": lines("108E", "153")]
        )
        #expect(RouteLineLayout(source: source, swapped: false)!.rows[0].transfers.map(\.shortName) == expected)
    }
    /// What comes from under the ground leads, whichever side of the road knows about it.
    @Test func theMetroLeadsTheTransfers() {
        let there = RouteStopPattern(headsign: "B", stops: [stop("a1", "A"), stop("b1", "B")], direction: "0")
        let back = RouteStopPattern(headsign: "A", stops: [stop("b2", "B"), stop("a2", "A")], direction: "1")
        var source = RouteLineSource(route: TransitRoute(id: "R", shortName: "72"), patterns: [there, back], transfersByStop: [
            "a1": [TransferLine(shortName: "9", color: ""), TransferLine(shortName: "909", color: "")],
            "a2": [TransferLine(shortName: "47", color: "", rank: 3), TransferLine(shortName: "9", color: "")],
        ])
        source.add(["a1": [TransferLine(shortName: "M3", color: "", rank: 0), TransferLine(shortName: "72", color: "")]])
        #expect(RouteLineLayout(source: source, swapped: false)!.rows[0].transfers.map(\.shortName) == ["M3", "47", "9", "909"])
    }
    @Test func multidirectionVariantsStillGiveTwoDirections() {
        let east = RouteStopPattern(headsign: "Örs", stops: [stop("d1", "Déli"), stop("o1", "Örs")], direction: "[multidirection]")
        let west = RouteStopPattern(headsign: "Déli", stops: [stop("o2", "Örs"), stop("d2", "Déli")], direction: "[multidirection]")
        let line = RouteLineLayout(source: RouteLineSource(route: route(), patterns: [east, west], transfersByStop: [:]), swapped: false)!
        #expect(line.backwardHeadsign == "Déli")
        #expect(line.rows.map { "\($0.forward?.id ?? "-") \($0.backward?.id ?? "-")" } == ["d1 d2", "o1 o2"])
    }
    @Test func oneWayLoopHasNoBackwardDirection() {
        let loop = RouteStopPattern(headsign: "Kör", stops: [stop("a", "A"), stop("b", "B"), stop("a2", "A")], direction: "0")
        let line = RouteLineLayout(source: RouteLineSource(route: route(), patterns: [loop], transfersByStop: [:]), swapped: true)!
        #expect(line.backwardHeadsign == nil)
        #expect(line.rows.count == 3)
    }
    @Test func sharedTerminusPlatformSitsOnTheDepartingSide() {
        let east = RouteStopPattern(headsign: "Örs", stops: [stop("d1", "Déli"), stop("o", "Örs")], direction: "0")
        let west = RouteStopPattern(headsign: "Déli", stops: [stop("o", "Örs"), stop("d2", "Déli")], direction: "1")
        let last = RouteLineLayout(source: RouteLineSource(route: route(), patterns: [east, west], transfersByStop: [:]), swapped: false)!.rows.last!
        #expect(last.forward == nil)
        #expect(last.backward?.id == "o")
        #expect(last.isShared)
    }
    @Test func lineReadsInTheChosenDirectionOnly() {
        let there = RouteStopPattern(headsign: "C", stops: [stop("a1", "A"), stop("x1", "X"), stop("c", "C")], direction: "0")
        let back = RouteStopPattern(headsign: "A", stops: [stop("c", "C"), stop("y2", "Y"), stop("a2", "A")], direction: "1")
        let source = RouteLineSource(route: route(), patterns: [there, back], transfersByStop: [:])
        let line = RouteLineLayout(source: source, swapped: false)!
        #expect(line.rows.map(\.name).contains("Y"))
        #expect(line.forwardRows.map(\.name) == ["A", "X", "C"])
        #expect(line.forwardRows.map(\.isTerminus) == [true, false, true])
        #expect(RouteLineLayout(source: source, swapped: true)!.forwardRows.map(\.name) == ["C", "Y", "A"])
    }
}
