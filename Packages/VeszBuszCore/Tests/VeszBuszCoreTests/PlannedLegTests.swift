import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct PlannedLegTests {
    private func leg(transit: Bool = false, meters: Int?, seconds: Int = 60, to: String = "B") -> PlannedLeg {
        let point = { PlannedStopPoint(stopId: $0, name: $0, lat: 47.5, lon: 19) }
        return PlannedLeg(
            mode: transit ? "BUS" : "WALK", isTransit: transit, routeShortName: transit ? "7" : nil, from: point("A"), to: point(to),
            departure: Date(timeIntervalSince1970: 0), arrival: Date(timeIntervalSince1970: Double(seconds)), durationSeconds: seconds,
            stopCount: 0, intermediateStops: [], alertIds: [], distanceMeters: meters
        )
    }

    private func itinerary(_ legs: [PlannedLeg]) -> PlannedItinerary {
        PlannedItinerary(
            id: "1", durationSeconds: 0, transitSeconds: 0, walkSeconds: 0, waitSeconds: 0, walkMeters: 0, transfers: 0,
            startTime: Date(timeIntervalSince1970: 0), endTime: Date(timeIntervalSince1970: 600), summary: "", alertCount: 0, alertSummaries: [], legs: legs
        )
    }

    @Test func walksInARowCountAsOne() {
        let shown = itinerary([leg(meters: 60, seconds: 50), leg(meters: 70, seconds: 55, to: "C"), leg(transit: true, meters: nil), leg(meters: 90)])
            .shownLegs(minWalkMeters: 100)
        #expect(shown.count == 2)
        #expect(shown[0].distanceMeters == 130)
        #expect(shown[0].durationSeconds == 105)
        #expect(shown[0].to.name == "C")
        #expect(shown[1].isTransit)
    }

    @Test func aRideStaysEvenWithoutADistance() {
        #expect(itinerary([leg(meters: 10), leg(transit: true, meters: nil), leg(transit: true, meters: nil)]).shownLegs().count == 2)
    }
}
