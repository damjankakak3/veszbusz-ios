import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = 1_790_000_000
private let lat = 47.5
private let metersPerDegLon = 75_207.0
private func lonAt(_ meters: Double) -> Double {
    19.0 + meters / metersPerDegLon
}
private let stops = (0...4).map { i in
    JourneyStop(
        stop: TransitStop(id: "S\(i)", name: "Stop \(i)", lat: lat, lon: 19.0 + Double(i) * 0.01),
        sequence: i,
        scheduledArrival: Date(epoch: t0 + i * 120)
    )
}
private let timetable = TripTimetable.create(stops: stops, shape: nil)!
private func fix(_ meters: Double, _ atSeconds: Int, accuracy: Double = 10, offsetLat: Double = 0.0) -> Fix {
    Fix(lat: lat + offsetLat, lon: lonAt(meters), accuracyMeters: accuracy, timeMs: (t0 + atSeconds) * 1000, speedMps: nil)
}
private func candidate(_ route: String, _ trip: String, _ delay: Int, terminal: String = "S4", moving: Bool = true) -> TimetableRideCandidate {
    TimetableRideCandidate(
    journey: OnboardJourney(
        vehicle: TrackedVehicle(vehicleId: "ghost_\(trip)", tripId: trip, routeId: route, lat: 0.0, lon: 0.0),
        route: TransitRoute(id: route, shortName: route),
        tripId: trip,
        stops: stops.dropLast(1) + [stops.last!.with { $0.stop.id = terminal }],
        currentStopIndex: 0
    ),
    timetable: timetable,
    fit: TimetableRideFit(metersAlong: 1000.0, delaySeconds: delay, stopIndex: 1, moving: moving)
)
}
private func vehicleAt(_ meters: Double, _ reportedAt: Int?, offsetLat: Double = 0.0) -> TrackedVehicle {
    TrackedVehicle(
    vehicleId: "v", tripId: "A", routeId: "44", lat: lat + offsetLat, lon: lonAt(meters),
    lastUpdate: reportedAt.map { Date(epoch: t0 + $0) }
)
}

/// The decision by trip ids, so it can be compared.
private enum Decision: Equatable { case start(String), ask([String]), none }
private func decide(_ candidates: [TimetableRideCandidate]) -> Decision {
    switch TimetableRideMatcher.decide(candidates) {
    case .start(let ride): .start(ride.journey.tripId)
    case .ask(let rides): .ask(rides.map(\.journey.tripId))
    case .none: .none
    }
}

@Suite struct TimetableRideMatcherTests {
    @Test func fitsMovingTraceWithDelay() throws {
        let trace = [fix(1000.0, 290), fix(1100.0, 300), fix(1200.0, 310)]
        let fit = try #require(TimetableRideMatcher.fit(timetable, fixes: trace))
        #expect(abs((118.0) - (Double(fit.delaySeconds))) <= 5.0)
        #expect(fit.stopIndex == 1)
        #expect(fit.moving)
        #expect(abs((1200.0) - (fit.metersAlong)) <= 5.0)
    }
    @Test func rejectsTraceOffLine() {
        let trace = [(1000.0, 290), (1100.0, 300), (1200.0, 310)].map { (m, s) in fix(m, s, offsetLat: 0.001) }
        #expect(TimetableRideMatcher.fit(timetable, fixes: trace) == nil)
    }
    @Test func rejectsBackwardTrace() {
        let trace = [fix(1200.0, 290), fix(1100.0, 300), fix(1000.0, 310)]
        #expect(TimetableRideMatcher.fit(timetable, fixes: trace) == nil)
    }
    @Test func rejectsImplausibleDelay() {
        let late = [fix(1000.0, 2980), fix(1100.0, 2990), fix(1200.0, 3000)]
        #expect(TimetableRideMatcher.fit(timetable, fixes: late) == nil)
        let early = [fix(2300.0, 40), fix(2400.0, 50), fix(2500.0, 60)]
        #expect(TimetableRideMatcher.fit(timetable, fixes: early) == nil)
    }
    @Test func fitsBusRunningThreeMinutesEarly() throws {
        // Due at ~1200 m around 192 s; the phone is there at 12 s.
        let trace = [fix(1000.0, -8), fix(1100.0, 2), fix(1200.0, 12)]
        let fit = try #require(TimetableRideMatcher.fit(timetable, fixes: trace))
        #expect(abs((-180.0) - (Double(fit.delaySeconds))) <= 5.0)
        #expect(fit.moving)
    }
    @Test func needsThreeAccurateFixes() {
        let trace = [fix(1000.0, 290), fix(1100.0, 300, accuracy: 80), fix(1200.0, 310)]
        #expect(TimetableRideMatcher.fit(timetable, fixes: trace) == nil)
    }
    @Test func stationaryTraceFits() throws {
        let trace = [fix(1000.0, 290), fix(1002.0, 300), fix(1000.0, 310)]
        let fit = try #require(TimetableRideMatcher.fit(timetable, fixes: trace))
        #expect(!(fit.moving))
    }
    @Test func rejectsPastLastStop() {
        let trace = [fix(2990.0, 600), fix(3000.0, 610), fix(3004.0, 620)]
        #expect(TimetableRideMatcher.fit(timetable, fixes: trace) == nil)
    }
    @Test func waitingAtFirstStopBeforeDepartureFits() throws {
        let trace = [fix(0.0, -200), fix(2.0, -190), fix(0.0, -180)]
        let fit = try #require(TimetableRideMatcher.fit(timetable, fixes: trace))
        #expect(fit.delaySeconds == 0)
        #expect(fit.stopIndex == 0)
    }
    @Test func liveMatchesBusReportingTheRidersDelay() {
        #expect(TimetableRideMatcher.liveMatches(timetable, riderDelaySeconds: 120, vehicle: vehicleAt(1000.0, 280)))
    }
    @Test func liveRejectsSchedulePlacedStandIn() {
        #expect(!(TimetableRideMatcher.liveMatches(timetable, riderDelaySeconds: 120, vehicle: vehicleAt(1000.0, 160))))
    }
    @Test func liveRejectsVehicleOffLine() {
        #expect(!(TimetableRideMatcher.liveMatches(timetable, riderDelaySeconds: 120, vehicle: vehicleAt(1000.0, 280, offsetLat: 0.002))))
    }
    @Test func liveRejectsUnknownReportTime() {
        #expect(!(TimetableRideMatcher.liveMatches(timetable, riderDelaySeconds: 120, vehicle: vehicleAt(1000.0, nil))))
    }
    @Test func decideSingleStarts() {
        #expect(decide([candidate("44", "A", 60)]) == .start("A"))
    }
    @Test func decideSingleStationaryAsks() {
        #expect(decide([candidate("44", "A", 60, moving: false)]) == .ask(["A"]))
    }
    @Test func decideTwoLinesAsks() {
        #expect(decide([candidate("44", "A", 300), candidate("420", "B", -30)]) == .ask(["B", "A"]))
    }
    @Test func sameLineOtherDirectionAsks() {
        let trips = [candidate("44", "A", 60, terminal: "S4"), candidate("44", "B", 90, terminal: "S0back")]
        #expect(decide(trips) == .ask(["A", "B"]))
    }
    @Test func sameLineSameDirectionAsks() {
        #expect(decide([candidate("44", "A", 420), candidate("44", "B", -180)]) == .ask(["B", "A"]))
    }
    @Test func decideNoneWhenEmpty() {
        #expect(decide([]) == .none)
    }
}
