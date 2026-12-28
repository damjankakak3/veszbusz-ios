import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = Date(epoch: 1_790_000_000)
private func at(_ minutes: Int) -> Date {
    Date(epoch: t0.epochSeconds + minutes * 60)
}
private let hid = PresetStopRef(stopId: "S1", name: "Híd utca", lat: 47.51, lon: 19.10)
private let kozep = PresetStopRef(stopId: "S2", name: "Közép utca", lat: 47.52, lon: 19.10)
private let village = PresetStopRef(stopId: "S4", name: "Falu, Fő utca", lat: 47.54, lon: 19.10)
private let hatar = PresetStopRef(stopId: "S3", name: "Határ H", lat: 47.53, lon: 19.10)
private let faluH = PresetStopRef(stopId: "S5", name: "Falu H", lat: 47.55, lon: 19.10)
private let leg22 = PresetLeg(id: "L22", boardStop: hid, alightStop: kozep, allowedRoutes: [PresetRouteRef(shortName: "22")])
private let leg33 = PresetLeg(id: "L33", boardStop: hid, alightStop: hatar, allowedRoutes: [PresetRouteRef(shortName: "33")])
private let preset = CommutePreset(id: "P", name: "Haza", startStop: hid, legs: [leg22, leg33])
private func step(_ leg: String, _ route: String, _ from: PresetStopRef, _ to: PresetStopRef, _ dep: Int, _ arr: Int, _ trip: String) -> BranchStep {
    BranchStep(legId: leg, boardStop: from, alightStop: to, routeShortName: route, routeId: nil, routeColor: "#009EE3", headsign: "felé", tripId: trip, departure: at(dep), arrival: at(arr), waitSecondsBefore: 0, live: true, tight: false, stopCount: 3)
}
private func branch(_ steps: BranchStep...) -> BranchResult {
    BranchResult(
    id: steps.map(\.tripId).joined(separator: "|"), steps: steps, legPath: steps.map { $0.legId },
    departure: steps.first!.departure, arrival: steps.last!.arrival, totalWaitSeconds: 0,
    transferCount: steps.count - 1, live: true, hasTightTransfer: false, fallbackArrival: nil,
    riskAdjustedArrival: steps.last!.arrival
)
}
private let evaluation = PresetEvaluation(
    presetId: "P", evaluatedAt: t0, startAt: t0,
    branches: [
        branch(step("L22", "22", hid, kozep, 4, 10, "T22"), step("L44", "44", kozep, village, 14, 30, "T44")),
        branch(step("L33", "33", hid, hatar, 6, 16, "T33"), step("LH5", "H5", hatar, faluH, 20, 28, "TH5"))
    ],
    failures: []
)
private let ridden = RiddenLeg(legId: "L11", route: TransitRoute(id: "BKK_0110", shortName: "11"), headsign: "Patak", boardName: "Telep", alightName: "Híd utca", departure: at(-15), arrival: at(-2), stopCount: 6)

@Suite struct RoutineShareSnapshotBuilderTests {
    @Test func transferShowsDoneRideNextOptionsAndAlternatives() {
        let state = RoutineTrackingState(
            preset: preset,
            phase: .waiting(.init(stop: hid, legs: [leg22, leg33], transfer: true)),
            ridden: [ridden],
            evaluation: evaluation,
            startedAt: at(-20)
        )
        let s = RoutineShareSnapshotBuilder.build(state, ridingJourney: nil, boardingStopIndex: 0, now: t0)!
        #expect(s.kind == "routine")
        #expect(s.phase == "transfer")
        #expect(s.legs.map { $0.status } == ["done", "upcoming", "upcoming"])
        #expect(s.legs.map { $0.route.short } == ["11", "22", "44"])
        // Legs without a stop list still say how many stops they cover, for the strip.
        #expect(s.legs.map { $0.stopCount } == [6, 3, 3])
        #expect(s.final?.stopName == "Falu, Fő utca")
        #expect(s.transfer?.atStop == "Híd utca")
        #expect(s.transfer?.candidates.map { $0.route.short } == ["22", "33"])
        #expect(s.alternatives!.map { $0.routeChain } == [["33", "H5"]])
        #expect(s.alternatives!.only.endStop == "Falu H")
    }
    @Test func alternativeWithoutARouteNameStillSendsANonEmptyChain() {
        let unnamed = evaluation.with { $0.branches = [
                evaluation.branches.first!,
                branch(step("L33", "", hid, hatar, 6, 16, "T33"), step("LH5", "H5", hatar, faluH, 20, 28, "TH5"))
            ] }
        let state = RoutineTrackingState(
            preset: preset,
            phase: .waiting(.init(stop: hid, legs: [leg22, leg33], transfer: true)),
            evaluation: unnamed,
            startedAt: at(-20)
        )
        let s = RoutineShareSnapshotBuilder.build(state, ridingJourney: nil, boardingStopIndex: 0, now: t0)!
        #expect(s.alternatives!.map { $0.routeChain } == [["?", "H5"]])
    }
    @Test func arrivalKeepsOnlyTheRidesAndTheEndStop() {
        let state = RoutineTrackingState(
            preset: preset,
            phase: .arrived(stop: village, at: at(30)),
            ridden: [ridden],
            evaluation: evaluation,
            startedAt: at(-20)
        )
        let s = RoutineShareSnapshotBuilder.build(state, ridingJourney: nil, boardingStopIndex: 0, now: t0)!
        #expect(s.phase == "arrived")
        #expect(s.legs.map { $0.status } == ["done"])
        #expect(s.final?.stopName == "Falu, Fő utca")
        #expect((s.alternatives ?? []) == [])
    }
    @Test func nothingToShareWhileStillLocatingWithoutAPlan() {
        let state = RoutineTrackingState(preset: preset, phase: .locating, startedAt: t0)
        #expect(RoutineShareSnapshotBuilder.build(state, ridingJourney: nil, boardingStopIndex: 0, now: t0) == nil)
    }
    @Test func stayOnDecisionKeepsTheCurrentEndStopAndOffersRidingOn() {
        let ride33 = RiddenLeg(legId: "L22", route: TransitRoute(id: "BKK_0330", shortName: "33"), headsign: "Határ H", boardName: "Híd utca", alightName: "Közép utca", departure: at(-8), arrival: at(-1))
        let state = RoutineTrackingState(
            preset: preset,
            phase: .waiting(.init(stop: kozep, legs: [], transfer: true, stayOn: StayOn(tripId: "T33", vehicleId: "V1", legs: [leg33]))),
            ridden: [ride33],
            startedAt: at(-20)
        )
        let s = RoutineShareSnapshotBuilder.build(state, ridingJourney: nil, boardingStopIndex: 0, now: t0)!
        #expect(s.final?.stopName == "Közép utca")
        #expect(s.final?.eta == at(-1).isoString)
        #expect(s.alternatives!.map { $0.routeChain } == [["33"]])
        #expect(s.alternatives!.only.endStop == "Határ H")
    }
}
