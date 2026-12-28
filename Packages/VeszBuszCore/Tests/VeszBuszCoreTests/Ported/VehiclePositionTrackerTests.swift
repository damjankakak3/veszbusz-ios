import Foundation
import Testing
@testable import VeszBuszCore

// Straight line along 47.5N; 0.01 deg lon ~= 751 m.
private let stops = [19.00, 19.01, 19.02, 19.03, 19.04].enumerated().map { i, lon in
    JourneyStop(
        stop: TransitStop(id: "S\(i)", name: "S\(i)", lat: 47.5, lon: lon),
        sequence: i,
        scheduledArrival: date("2026-09-25T12:00:00Z")
    )
}
private let geo = RouteGeometry.build(stops: stops, shape: nil)!
private func journey(_ vLon: Double, vLat: Double = 47.5) -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(vehicleId: "V", tripId: "T", routeId: "R", lat: vLat, lon: vLon),
    route: TransitRoute(id: "R", shortName: "7"),
    tripId: "T",
    stops: stops,
    currentStopIndex: 0
)
}
private func fix(_ lon: Double, speed: Double = 10, accuracy: Double = 8, age: Int = 1_000) -> PhoneFix {
    PhoneFix(point: GeoPt(lat: 47.5, lon: lon), accuracyMeters: accuracy, speedMps: speed, ageMs: age)
}

@Suite struct VehiclePositionTrackerTests {
    @Test func feedOnlyWithoutPhone() {
        var t = VehiclePositionTracker()
        let p = t.update(geometry: geo, journey: journey(19.005), fix: nil)!
        #expect(p.source == PositionSource.feed)
        #expect(abs((375.0) - (p.meters)) <= 5.0)
    }
    @Test func movingPhoneNearTheFeedTakesOver() {
        var t = VehiclePositionTracker()
        _ = t.update(geometry: geo, journey: journey(19.005), fix: nil)
        // Feed lags at 19.005, phone already at 19.007 and moving.
        let p = t.update(geometry: geo, journey: journey(19.005), fix: fix(19.007))!
        #expect(p.source == PositionSource.phone)
        #expect(abs((526.0) - (p.meters)) <= 5.0)
        #expect(abs((375.0) - (p.feedMeters!)) <= 5.0)
    }
    @Test func standingPhoneAtAStopAheadNeverTakesOver() {
        var t = VehiclePositionTracker()
        _ = t.update(geometry: geo, journey: journey(19.005), fix: nil)
        let p = t.update(geometry: geo, journey: journey(19.006), fix: fix(19.008, speed: 0))!
        #expect(p.source == PositionSource.feed)
    }
    @Test func inaccurateOrOldFixIsIgnored() {
        var t = VehiclePositionTracker()
        _ = t.update(geometry: geo, journey: journey(19.005), fix: nil)
        #expect(t.update(geometry: geo, journey: journey(19.005), fix: fix(19.007, accuracy: 60))!.source == PositionSource.feed)
        #expect(t.update(geometry: geo, journey: journey(19.005), fix: fix(19.007, age: 20_000))!.source == PositionSource.feed)
    }
    @Test func riderLeavesWhenFeedRunsAhead() {
        var t = VehiclePositionTracker()
        _ = t.update(geometry: geo, journey: journey(19.005), fix: nil)
        _ = t.update(geometry: geo, journey: journey(19.005), fix: fix(19.007))
        // Phone stays at 19.007 while the feed moves 600 m ahead of $0.
        let p = t.update(geometry: geo, journey: journey(19.015), fix: fix(19.007, speed: 0))!
        #expect(p.source == PositionSource.feed)
        #expect(abs((1_126.0) - (p.meters)) <= 5.0)
    }
    @Test func switchingBackToLaggingFeedDoesNotMoveBackwards() {
        var t = VehiclePositionTracker()
        _ = t.update(geometry: geo, journey: journey(19.005), fix: nil)
        let onPhone = t.update(geometry: geo, journey: journey(19.005), fix: fix(19.007))!
        let p = t.update(geometry: geo, journey: journey(19.006), fix: nil)!
        #expect(abs((onPhone.meters) - (p.meters)) <= 0.001)
    }
    @Test func invalidFeedPositionHoldsLastOne() {
        var t = VehiclePositionTracker()
        let before = t.update(geometry: geo, journey: journey(19.005), fix: nil)!
        let p = t.update(geometry: geo, journey: journey(0.0, vLat: 0.0), fix: nil)
        #expect(p != nil)
        #expect(abs((before.meters) - (p!.meters)) <= 0.001)
        #expect(p?.feedMeters == nil)
    }
}
