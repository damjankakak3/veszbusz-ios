import Foundation
import Testing
@testable import VeszBuszCore

private let m2 = ShareRoute(short: "M2", color: "#E41B23", textColor: "#FFFFFF", type: "SUBWAY")
private let h8 = ShareRoute(short: "H8", color: "#ED677E", textColor: nil, type: "SUBURBAN_RAILWAY")
private func leg(_ route: ShareRoute, _ status: String, _ alight: String, _ arrival: String?) -> ShareLeg {
    ShareLeg(
    route: route, headsign: alight, board: "A", alight: alight, status: status,
    departure: nil, arrival: arrival, delaySec: nil, stops: [], currentStopIndex: nil
)
}
private func snapshot(legs: [ShareLeg], final: ShareFinal?) -> ShareSnapshot {
    ShareSnapshot(
    kind: "routine", updatedAt: "2026-10-09T18:00:00Z", live: true, phase: "riding", final: final, legs: legs
)
}

@Suite struct ShareHandoffsTests {
    @Test func usesTheRideOnNowAndTheTripSFinalStop() {
        let s = snapshot(
            legs: [leg(m2, "done", "Örs vezér tere", "2026-10-09T18:10:00Z"), leg(h8, "current", "Mátyásföld alsó", "2026-10-09T18:25:00Z")],
            final: ShareFinal(stopName: "Mátyásföld alsó", eta: "2026-10-09T18:26:00Z", delaySec: 60)
        )
        let handoff = ShareHandoff(token: "AbCdEfGhIjKl", snapshot: s)
        #expect(handoff.token == "AbCdEfGhIjKl")
        #expect(handoff.route == "H8")
        #expect(handoff.final == "Mátyásföld alsó")
        #expect(handoff.eta == "2026-10-09T18:26:00Z")
    }
    @Test func betweenRidesItNamesTheNextRideAndFallsBackToTheLastLegWithoutAFinal() {
        let s = snapshot(
            legs: [leg(m2, "done", "Örs vezér tere", nil), leg(h8, "upcoming", "Mátyásföld alsó", "2026-10-09T18:25:00Z")],
            final: nil
        )
        let handoff = ShareHandoff(token: "AbCdEfGhIjKl", snapshot: s)
        #expect(handoff.token == "AbCdEfGhIjKl")
        #expect(handoff.route == "H8")
        #expect(handoff.final == "Mátyásföld alsó")
        #expect(handoff.eta == "2026-10-09T18:25:00Z")
    }
    @Test func beforeTheFirstSnapshotOnlyTheLinkGoesOut() {
        let handoff = ShareHandoff(token: "AbCdEfGhIjKl", snapshot: nil)
        #expect(handoff.token == "AbCdEfGhIjKl")
        #expect(handoff.route == nil)
        #expect(handoff.final == nil)
        #expect(handoff.eta == nil)
    }
}
