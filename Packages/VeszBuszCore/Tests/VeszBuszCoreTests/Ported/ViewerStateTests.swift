import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = date("2026-10-09T18:00:00Z").epochMs
private func at(_ minutes: Int) -> String {
    Date(epochMs: t0 + minutes * 60_000).isoString
}
private let m2 = ShareRoute(short: "M2", color: "#E41B23", textColor: "#FFFFFF", type: "SUBWAY")
private let h8 = ShareRoute(short: "H8", color: "#ED677E", textColor: nil, type: "SUBURBAN_RAILWAY")
private func m2Leg(status: String = "current", current: Int? = 3) -> ShareLeg {
    ShareLeg(
    route: m2,
    headsign: "Örs vezér tere",
    board: "Deák Ferenc tér",
    alight: "Örs vezér tere",
    status: status,
    departure: at(1),
    arrival: at(12),
    delaySec: 120,
    stops: [
        ShareStop(name: "Deák Ferenc tér", scheduled: at(1), predicted: nil, state: "passed"),
        ShareStop(name: "Astoria", scheduled: at(3), predicted: nil, state: "passed"),
        ShareStop(name: "Blaha Lujza tér", scheduled: at(5), predicted: nil, state: "passed"),
        ShareStop(name: "Keleti pályaudvar", scheduled: at(7), predicted: nil, state: "current"),
        ShareStop(name: "Puskás Ferenc Stadion", scheduled: at(9), predicted: nil, state: "upcoming"),
        ShareStop(name: "Pillangó utca", scheduled: at(10), predicted: nil, state: "upcoming"),
        ShareStop(name: "Örs vezér tere", scheduled: at(10), predicted: at(12), state: "destination")
    ],
    currentStopIndex: current
)
}
private func snapshot(legs: [ShareLeg] = [m2Leg()], live: Bool = true, phase: String = "riding", kind: String = "single", final: ShareFinal? = ShareFinal(stopName: "Örs vezér tere", eta: at(12), delaySec: 120), transfer: ShareTransfer? = nil, alternatives: [ShareAlternative]? = nil) -> ShareSnapshot {
    ShareSnapshot(
    kind: kind, updatedAt: at(7), live: live, phase: phase,
    final: final, legs: legs, transfer: transfer, alternatives: alternatives
)
}
private func active(_ s: ShareSnapshot?, updatedMin: Int = 7) -> PublicShareView {
    PublicShareView(status: "active", updatedAt: t0 + updatedMin * 60_000, snapshot: s)
}

@Suite struct ViewerStateTests {
    @Test func nothingYetWaitingForTheFirstUpdateAndEnded() {
        #expect(ViewerState(nil, nowMs: t0) == .loading)
        #expect(ViewerState(active(nil), nowMs: t0) == .waiting)
        #expect(ViewerState(PublicShareView(status: "ended"), nowMs: t0) == .ended)
        // An arrival summary without data has nothing to show.
        #expect(ViewerState(PublicShareView(status: "arrived", endedAt: t0), nowMs: t0) == .ended)
    }
    @Test func aLiveRideShowsTheCountdownStopsLeftAndTheNextStop() {
        let now = t0 + 7 * 60_000
        let trip = ViewerState(active(snapshot()), nowMs: now).trip!
        #expect(trip.mode == ViewerMode.live)
        #expect(!(trip.stale))
        #expect(trip.finalName == "Örs vezér tere")
        #expect(trip.minutesLeft == 5)
        #expect(trip.delayMinutes == 2)
        #expect(trip.stopsLeft == 3)
        #expect(trip.nextMinutes == 2)
        #expect(trip.riding)
        #expect(trip.route.short == "M2")
        #expect(trip.stops.map { $0.state } == [ViewerStopState.passed, ViewerStopState.passed, ViewerStopState.passed, ViewerStopState.current, ViewerStopState.upcoming, ViewerStopState.upcoming, ViewerStopState.destination])
        // The destination uses the predicted time.
        #expect(trip.stops.last!.minutesFromNow == 5)
        #expect(abs((6 / 11) - (trip.progress)) <= 0.001)
        #expect(trip.chain.isEmpty)
    }
    @Test func aStopMinutesAwayIsHeadedForAndAShortGapIsNot() {
        let early = ViewerState(active(snapshot()), nowMs: t0 - 10 * 60_000).trip!
        #expect(early.stops[early.currentIndex].isApproaching)
        #expect(early.ageMinutes == 0) // a phone running behind does not see the future
        let there = ViewerState(active(snapshot()), nowMs: t0 + 9 * 60_000).trip!
        #expect(!there.stops[there.currentIndex].isApproaching)
        #expect(there.ageMinutes == 2)
        #expect(there.nextRide == nil)
    }

    @Test func aRoutineYetToLeaveSaysFromWhereAndWhen() {
        let first = m2Leg(status: "upcoming").with { $0.stops = []; $0.currentStopIndex = nil }
        let trip = ViewerState(active(snapshot(legs: [first], phase: "waiting", kind: "routine")), nowMs: t0 - 5 * 60_000).trip!
        #expect(trip.nextRide?.board == first.board)
        #expect(trip.nextRide?.departureMs != nil)
    }

    @Test func withoutCurrentStopIndexTheCurrentStopComesFromTheStopStates() {
        let trip = ViewerState(active(snapshot(legs: [m2Leg(current: nil)])), nowMs: t0).trip!
        #expect(trip.currentIndex == 3)
        #expect(trip.destinationIndex == 6)
    }
    @Test func noUpdateForThreeMinutesMakesALiveTripStale() {
        let trip = ViewerState(active(snapshot(), updatedMin: 7), nowMs: t0 + 10 * 60_000).trip!
        #expect(trip.stale)
        let fresh = ViewerState(active(snapshot(), updatedMin: 7), nowMs: t0 + 9 * 60_000).trip!
        #expect(!(fresh.stale))
    }
    @Test func aScheduleOnlyRideIsMarkedAndNeverStale() {
        let trip = ViewerState(active(snapshot(live: false), updatedMin: 0), nowMs: t0 + 30 * 60_000).trip!
        #expect(trip.mode == ViewerMode.schedule)
        #expect(!(trip.stale))
    }
    @Test func arrivalKeepsTheSummaryAndTheTripLength() {
        let view = PublicShareView(
            status: "arrived", updatedAt: t0 + 12 * 60_000, endedAt: t0 + 13 * 60_000, snapshot: snapshot(phase: "arrived")
        )
        let trip = ViewerState(view, nowMs: t0 + 14 * 60_000).trip!
        #expect(trip.mode == ViewerMode.arrived)
        #expect(trip.endedAtMs == t0 + 13 * 60_000)
        #expect(trip.totalMinutes == 12)
        #expect(!(trip.riding))
        #expect(trip.stops.isEmpty)
        #expect(trip.stopsLeft == nil)
    }
    @Test func finalEtaFallsBackToTheLastLegAndThenItsDestinationStop() {
        let noFinal = snapshot(final: nil)
        #expect(ViewerTrip.finalEta(noFinal) == t0 + 12 * 60_000)
        let noArrival = snapshot(legs: [m2Leg().with { $0.arrival = nil }], final: nil)
        #expect(ViewerTrip.finalEta(noArrival) == t0 + 12 * 60_000)
        let trip = ViewerState(active(noFinal), nowMs: t0).trip!
        #expect(trip.finalName == "Örs vezér tere")
    }
    @Test func aRoutineBetweenRidesShowsTheChainAndWhereTheNextRideLeaves() {
        let done = m2Leg(status: "done").with { $0.stops = []; $0.currentStopIndex = nil; $0.stopCount = 6 }
        let next = ShareLeg(
            route: h8, headsign: "Gödöllő", board: "Örs vezér tere", alight: "Mátyásföld alsó",
            status: "upcoming", departure: at(18), arrival: at(30), delaySec: nil,
            stops: [], currentStopIndex: nil, stopCount: 7
        )
        let s = snapshot(legs: [done, next], phase: "transfer", kind: "routine", final: ShareFinal(stopName: "Mátyásföld alsó", eta: at(30), delaySec: nil), transfer: ShareTransfer(atStop: "Örs vezér tere", candidates: [ShareTransferCandidate(route: h8, departure: at(18), live: false)]))
        let trip = ViewerState(active(s), nowMs: t0 + 14 * 60_000).trip!
        #expect(trip.route.short == "H8")
        #expect(trip.chain.map(\.route.short) == ["M2", "H8"])
        #expect(trip.chain.map(\.done) == [true, false])
        #expect(trip.chain[1].current)
        #expect(!(trip.riding))
        #expect(trip.transfer?.atStop == "Örs vezér tere")
        #expect(!(trip.transfer!.waiting))
        #expect(trip.transfer!.candidates.only.departureMs == t0 + 18 * 60_000)
        #expect(trip.minutesLeft == 16)
    }
    @Test func aSingleRideListsItsTimesBothEndsAndWhatIsLeft() {
        let leg = m2Leg().with { $0.headsign = "Örs vezér tere felé" }
        let trip = ViewerState(active(snapshot(legs: [leg])), nowMs: t0 + 7 * 60_000).trip!
        let ride = trip.rides.only
        #expect(ride.status == RideStatus.current)
        #expect(ride.board == "Deák Ferenc tér")
        #expect(ride.alight == "Örs vezér tere")
        #expect(ride.headsign == "Örs vezér tere felé")
        #expect(ride.departureMs == t0 + 1 * 60_000)
        #expect(ride.arrivalMs == t0 + 12 * 60_000)
        #expect(ride.rideMinutes == 11)
        #expect(ride.stopsLeft == 3)
        #expect(ride.minutesLeft == 5)
        #expect(ride.stopCount == nil)
        #expect(ride.leavesInMinutes == nil)
        #expect(ride.transferAfter == nil)
        #expect(trip.journeyMinutes == 11)
        #expect(trip.alternatives.isEmpty)
    }
    @Test func aHeadsignThatOnlyRepeatsTheAlightingStopIsLeftOut() {
        let trip = ViewerState(active(snapshot()), nowMs: t0).trip!
        #expect(trip.rides.only.headsign == nil)
    }
    @Test func aRoutineListsEveryRideTheChangesBetweenThemAndTheOtherEndings() {
        let done = m2Leg(status: "done").with { $0.stops = []; $0.currentStopIndex = nil; $0.stopCount = 6 }
        let next = ShareLeg(
            route: h8, headsign: "Gödöllő", board: "Örs vezér tere", alight: "Mátyásföld alsó",
            status: "upcoming", departure: at(18), arrival: at(30), delaySec: nil,
            stops: [], currentStopIndex: nil, stopCount: 7
        )
        let s = snapshot(legs: [done, next], phase: "transfer", kind: "routine", final: ShareFinal(stopName: "Mátyásföld alsó", eta: at(30), delaySec: nil), transfer: ShareTransfer(atStop: "Örs vezér tere", candidates: [ShareTransferCandidate(route: h8, departure: at(18), live: false)]), alternatives: [ShareAlternative(routeChain: ["M2", "H5"], endStop: "Határ", eta: at(34))])
        let trip = ViewerState(active(s), nowMs: t0 + 14 * 60_000).trip!
        let first = trip.rides[0], second = trip.rides[1]
        #expect(first.status == RideStatus.done)
        #expect(first.stopCount == 6)
        #expect(first.rideMinutes == 11)
        #expect(first.stopsLeft == nil)
        #expect(first.minutesLeft == nil)
        // Off the metro, waiting for the train: six minutes between the two.
        #expect(first.transferAfter == ViewerRideTransfer(now: true, waitMinutes: 6))
        #expect(second.status == RideStatus.upcoming)
        #expect(second.headsign == "Gödöllő")
        #expect(second.leavesInMinutes == 4)
        #expect(second.stopCount == 7)
        #expect(second.rideMinutes == 12)
        #expect(second.transferAfter == nil)
        #expect(trip.journeyMinutes == 29)
        #expect(trip.transfer!.candidates.only.minutes == 4)
        #expect(trip.alternatives.only == ViewerAlternative(routes: ["M2", "H5"], endStop: "Határ", etaMs: t0 + 34 * 60_000))
    }
    @Test func aChangeStillAheadIsNotMarkedAsHappeningNow() {
        let next = ShareLeg(
            route: h8, headsign: "Gödöllő", board: "Örs vezér tere", alight: "Mátyásföld alsó",
            status: "upcoming", departure: at(12), arrival: at(30), delaySec: nil,
            stops: [], currentStopIndex: nil
        )
        let trip = ViewerState(active(snapshot(legs: [m2Leg(), next], kind: "routine")), nowMs: t0 + 7 * 60_000).trip!
        // The train leaves the minute the metro arrives: a change with no wait to show.
        #expect(trip.rides.first!.transferAfter == ViewerRideTransfer(now: false, waitMinutes: nil))
        #expect(trip.rides.last!.stopCount == nil)
    }
    @Test func stopToStopPiecesOfOneLineReadAsASingleRide() {
        let bus = ShareRoute(short: "11", color: "#009FE3", textColor: "#FFFFFF", type: "BUS")
        let other = ShareRoute(short: "12A", color: "#009FE3", textColor: "#FFFFFF", type: "BUS")
        func piece(_ from: String, _ to: String, _ dep: Int, _ arr: Int, _ count: Int) -> ShareLeg {
        ShareLeg(
            route: bus, headsign: "Telep", board: from, alight: to, status: "upcoming",
            departure: at(dep), arrival: at(arr), delaySec: nil, stops: [], currentStopIndex: nil, stopCount: count
        )
    }
        let last = ShareLeg(
            route: other, headsign: "Telep", board: "Piac tér", alight: "Telep", status: "upcoming",
            departure: at(14), arrival: at(27), delaySec: nil, stops: [], currentStopIndex: nil, stopCount: 11
        )
        let s = snapshot(legs: [piece("Iskola", "Malom", 0, 1, 1), piece("Malom", "Kert utca", 1, 2, 1),
                piece("Kert utca", "Piac tér", 2, 4, 2), last], phase: "waiting", kind: "routine", final: ShareFinal(stopName: "Telep", eta: at(27), delaySec: nil))
        let trip = ViewerState(active(s), nowMs: t0 - 5 * 60_000).trip!
        #expect(trip.rides.map { $0.route.short } == ["11", "12A"])
        let first = trip.rides.first!
        #expect(first.board == "Iskola")
        #expect(first.alight == "Piac tér")
        #expect(first.stopCount == 4)
        #expect(first.rideMinutes == 4)
        #expect(first.leavesInMinutes == 5)
        #expect(first.transferAfter == ViewerRideTransfer(now: false, waitMinutes: 10))
    }
    @Test func brokenTimesDoNotCrashTheView() {
        let s = snapshot(legs: [m2Leg().with { $0.departure = "?"; $0.arrival = "?" }], final: ShareFinal(stopName: "X", eta: "not a time", delaySec: nil))
        let trip = ViewerState(active(s), nowMs: t0).trip!
        #expect(trip.finalName == "X")
        // Falls back to the destination stop's predicted time.
        #expect(trip.etaMs == t0 + 12 * 60_000)
        let ride = trip.rides.only
        #expect(ride.departureMs == nil)
        #expect(ride.rideMinutes == nil)
        #expect(ride.minutesLeft == nil)
        #expect(trip.journeyMinutes == nil)
    }
    @Test func groupViewListsTheSoonestArrivalFirstAndMarksThisPhone() {
        let early = snapshot()
        let late = snapshot(legs: [m2Leg().with { $0.route = h8 }], final: ShareFinal(stopName: "Örs vezér tere", eta: at(14), delaySec: 0))
        let group = PublicGroupView(
            status: "active",
            members: [
                PublicGroupView.Member(token: "AnnaToken123", name: "Anna", share: active(late)),
                PublicGroupView.Member(token: "BelaToken123", name: "Béla", owner: true, share: active(early))
            ]
        )
        guard case .active(let commonFinal, let firstArrivalMs, let members) = GroupState(group, nowMs: t0, myShareToken: "BelaToken123") else {
            Issue.record("not active")
            return
        }
        #expect(members.map { $0.name } == ["Béla", "Anna"])
        #expect(members[0].isMe && members[0].owner)
        #expect(commonFinal == "Örs vezér tere")
        #expect(firstArrivalMs == t0 + 12 * 60_000)
    }
    @Test func groupWithoutASharedDestinationOrWithAMemberStillLoadingHasNoCommonTarget() {
        let group = PublicGroupView(
            status: "active",
            members: [
                PublicGroupView.Member(token: "BelaToken123", name: "Béla", share: active(snapshot())),
                PublicGroupView.Member(token: "AnnaToken123", name: "Anna", share: active(nil))
            ]
        )
        guard case .active(let commonFinal, _, let members) = GroupState(group, nowMs: t0, myShareToken: nil) else {
            Issue.record("not active")
            return
        }
        #expect(commonFinal == nil)
        #expect(members.last!.name == "Anna")
        #expect(GroupState(PublicGroupView(status: "ended"), nowMs: t0, myShareToken: nil) == .ended)
        #expect(GroupState(nil, nowMs: t0, myShareToken: nil) == .loading)
    }
}
