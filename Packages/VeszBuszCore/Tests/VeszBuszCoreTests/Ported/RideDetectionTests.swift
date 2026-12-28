import Foundation
import Testing
@testable import VeszBuszCore

private let now = Date(epoch: 1_790_000_000)
private func bus(_ lat: Double, _ lon: Double, trip: String = "BKK_D200", age: Int = 20) -> TrackedVehicle {
    TrackedVehicle(
    vehicleId: "V-\(trip)", tripId: trip, routeId: "BKK_0330", routeShortName: "33",
    lat: lat, lon: lon, lastUpdate: Date(epoch: now.epochSeconds - age)
)
}

// The phone at 15 m/s, the matcher's 33 reported 292 m behind it.
private let phone = Fix(lat: 47.139386, lon: 19.856141, accuracyMeters: 4, timeMs: now.epochMs, speedMps: 15.4)
private let lagging = bus(47.140575, 19.854122)

@Suite struct RideDetectionTests {
    @Test func theMatchersVehicleIsKeptThoughItsPositionLagsBehind() {
        #expect(BoardingDetector.rideCandidate([lagging], fix: phone, bearing: nil, now: now, fromMatcher: true)?.tripId == "BKK_D200")
    }
    @Test func aVehicleThatFarFromTheNearbyListIsNotTheRide() {
        #expect(BoardingDetector.rideCandidate([lagging], fix: phone, bearing: nil, now: now, fromMatcher: false) == nil)
    }
    @Test func theMatchersNearestVehicleWins() {
        let near = bus(47.139500, 19.856000, trip: "NEAR")
        #expect(BoardingDetector.rideCandidate([lagging, near], fix: phone, bearing: nil, now: now, fromMatcher: true)?.tripId == "NEAR")
    }
    @Test func staleOrFarOffMatcherVehiclesAreNotTheRide() {
        #expect(BoardingDetector.rideCandidate([bus(47.140575, 19.854122, age: 600)], fix: phone, bearing: nil, now: now, fromMatcher: true) == nil)
        #expect(BoardingDetector.rideCandidate([bus(47.15, 19.856141)], fix: phone, bearing: nil, now: now, fromMatcher: true) == nil) // ~1.2 km
    }
    @Test func matcherHitsConfirmAfterFiftyMetres() {
        // Two matcher hits 55 m apart.
        var ride = CoMovement(hitsNeeded: 2, travelMeters: 50.0)
        #expect(ride.hit("T", Fix(lat: 47.140898, lon: 19.853570, accuracyMeters: 4, timeMs: 0, speedMps: 10.6)) == false)
        #expect(ride.hit("T", Fix(lat: 47.140575, lon: 19.854122, accuracyMeters: 4, timeMs: 4_000, speedMps: 12.3)) == true)
    }
    @Test func fixesEighteenSecondsApartShowARide() {
        // 263 m in 18 s.
        let fixes = [Fix(lat: 47.141037, lon: 19.853228, accuracyMeters: 4, timeMs: 0, speedMps: nil), Fix(lat: 47.139498, lon: 19.855895, accuracyMeters: 4, timeMs: 18_000, speedMps: nil)]
        #expect(BoardingDetector.isMoving(fixes))
    }
}

private let t0 = 1_790_000_000
private let stop = PresetStopRef(stopId: "BKK_F90145", name: "Telep, Kezdő út", lat: 47.141258, lon: 19.851741)
private let other = PresetStopRef(stopId: "BKK_F90218", name: "Közép utca", lat: 47.131487, lon: 19.889132)
private func step(_ trip: String, _ route: String, _ departsAt: Int, live: Bool = true) -> BranchStep {
    BranchStep(
    legId: "l0_0", boardStop: stop, alightStop: other, routeShortName: route, routeId: nil,
    routeColor: nil, headsign: "", tripId: trip,
    departure: Date(epoch: t0 + departsAt), arrival: Date(epoch: t0 + departsAt + 480),
    waitSecondsBefore: 0, live: live, tight: false, stopCount: 5
)
}
private func at(_ seconds: Int) -> Date {
    Date(epoch: t0 + seconds)
}
private let late22 = step("BKK_D100", "22", 0)
private let next33 = step("BKK_D1", "33", 720)
private let next22 = step("BKK_D2", "22", 1140)

@Suite struct RecentDeparturesTests {
    @Test func aLateBusThePlanDroppedIsStillWatched() {
        var recent = RecentDepartures()
        _ = recent.watch(stopId: stop.stopId, steps: [late22, next33], now: at(-60), ignored: [])
        // The plan moved on, the 22 had not left yet.
        let watched = recent.watch(stopId: stop.stopId, steps: [next33, next22], now: at(12), ignored: [])
        #expect(watched.map { $0.tripId } == ["BKK_D100", "BKK_D1", "BKK_D2"])
    }
    @Test func itIsForgottenTenMinutesAfterItsTime() {
        var recent = RecentDepartures()
        _ = recent.watch(stopId: stop.stopId, steps: [late22], now: at(-60), ignored: [])
        #expect(recent.watch(stopId: stop.stopId, steps: [], now: at(590), ignored: []).count == 1)
        #expect(recent.watch(stopId: stop.stopId, steps: [], now: at(610), ignored: []) == [])
    }
    @Test func anotherStopStartsAfresh() {
        var recent = RecentDepartures()
        _ = recent.watch(stopId: stop.stopId, steps: [late22], now: at(-60), ignored: [])
        #expect(recent.watch(stopId: other.stopId, steps: [], now: at(10), ignored: []) == [])
    }
    @Test func ignoredAndTimetableTripsAreNotKept() {
        var recent = RecentDepartures()
        _ = recent.watch(stopId: stop.stopId, steps: [late22, step("volan_1", "44", 0, live: false)], now: at(-60), ignored: [])
        #expect(recent.watch(stopId: stop.stopId, steps: [], now: at(10), ignored: ["BKK_D100"]) == [])
    }
}
