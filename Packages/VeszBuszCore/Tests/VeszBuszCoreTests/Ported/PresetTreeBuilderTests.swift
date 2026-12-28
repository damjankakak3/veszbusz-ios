import Foundation
import Testing
@testable import VeszBuszCore

private func stop(_ id: String) -> PresetStopRef {
    PresetStopRef(stopId: id, name: id)
}
private func route(_ name: String) -> PresetRouteRef {
    PresetRouteRef(shortName: name, routeId: "BKK_\(name)")
}
private func leg(_ board: String, _ alight: String, _ routes: String...) -> LegSpec {
    LegSpec(boardStop: stop(board), alightStop: stop(alight), routes: routes.map { route($0) })
}

@Suite struct PresetTreeBuilderTests {
    @Test func branchesSharingAFirstLegAreMergedIntoOneNode() {
        let legs = PresetTree.build(
            [
                [leg("A", "B", "22", "33"), leg("B", "C", "44")],
                [leg("A", "B", "22", "33"), leg("B", "D", "449")]
            ]
        )

        #expect(legs.count == 1)
        #expect(legs[0].next.map { $0.allowedRoutes.only.shortName } == ["44", "449"])
        #expect(legs[0].next.map { $0.boardStop.stopId } == ["B", "B"])
    }
    @Test func branchesDivergingAtTheFirstLegStaySeparateRoots() {
        let legs = PresetTree.build(
            [
                [leg("A", "KOZEP", "22"), leg("KOZEP", "FALU", "44")],
                [leg("A", "HATAR", "33"), leg("HATAR", "FALUH", "H5")]
            ]
        )

        #expect(legs.count == 2)
        #expect(legs.map { $0.alightStop.stopId } == ["KOZEP", "HATAR"])
        #expect(legs.map { $0.id } == ["l0", "l1"])
        #expect(legs[0].next.only.id == "l0_0")
    }
    @Test func sameStopsButDifferentAcceptableRoutesDoNotMerge() {
        let legs = PresetTree.build(
            [
                [leg("A", "B", "22")],
                [leg("A", "B", "33")]
            ]
        )

        #expect(legs.count == 2)
    }
    @Test func flattenIsTheInverseOfBuild() {
        let branches = [
            [leg("A", "B", "22", "33"), leg("B", "C", "44")],
            [leg("A", "B", "22", "33"), leg("B", "D", "449")],
            [leg("A", "E", "33"), leg("E", "F", "H5")]
        ]

        let roundTripped = PresetTree.flatten(PresetTree.build(branches))

        #expect(roundTripped.count == branches.count)
        #expect(roundTripped == branches)
    }
    @Test func emptyBranchesAreIgnored() {
        #expect(PresetTree.build([[], []]) == [])
    }
}
