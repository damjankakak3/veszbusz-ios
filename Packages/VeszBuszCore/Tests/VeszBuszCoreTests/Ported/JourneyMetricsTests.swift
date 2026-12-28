import Foundation
import Testing
@testable import VeszBuszCore

private let now = date("2026-09-25T12:30:00Z")
private func stop(_ id: String, _ lon: Double, _ scheduled: String, _ predicted: String? = nil) -> JourneyStop {
    JourneyStop(
    stop: TransitStop(id: id, name: "Stop \(id)", lat: 47.5, lon: lon),
    sequence: 0,
    scheduledArrival: date(scheduled),
    predictedArrival: predicted.map { date($0) }
)
}

// Four stops ~751 m apart along 47.5N.
private let stops = [
    stop("A", 19.00, "2026-09-25T12:20:00Z"),
    stop("B", 19.01, "2026-09-25T12:28:00Z"),
    stop("C", 19.02, "2026-09-25T12:34:00Z", "2026-09-25T12:36:00Z"),
    stop("D", 19.03, "2026-09-25T12:40:00Z", "2026-09-25T12:42:00Z")
]
private func journey(current: Int, vLon: Double, dest: Int? = nil) -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(vehicleId: "V", tripId: "T", routeId: "R", lat: 47.5, lon: vLon),
    route: TransitRoute(id: "R", shortName: "7"),
    tripId: "T",
    stops: stops,
    currentStopIndex: current,
    destinationStopIndex: dest
)
}
private let geo = RouteGeometry.build(stops: stops, shape: nil)!
private let moving = SpeedReading(kmh: 40.0, source: SpeedSource.gps)

@Suite struct JourneyMetricsTests {
    @Test func terminusIsDestinationWhenNoneChosen() {
        let j = journey(current: 1, vLon: 19.015)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: now)!
        #expect(m.destinationIsTerminus)
        #expect(m.destinationName == "Stop D")
        #expect(m.destinationIndex == 3)
        #expect(abs((1_126.0) - (m.metersRemaining!)) <= 10.0) // from 19.015 to 19.03
        #expect(m.delayMinutes == 2)
        #expect(m.arrival == date("2026-09-25T12:42:00Z"))
    }
    @Test func nextStopMinutesAndDistance() {
        let j = journey(current: 1, vLon: 19.015, dest: 2)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: now)!
        #expect(!(m.isStopped))
        #expect(m.nextStopName == "Stop C")
        #expect(m.minutesToNextStop == 6) // predicted 12:36, now 12:30
        #expect(abs((375.0) - (m.metersToNextStop!)) <= 10.0)
        #expect(!(m.destinationIsTerminus))
    }
    /// Late, with the prediction already behind the clock: it still has the way to go.
    @Test(arguments: [(RouteType.bus, 1), (.rail, 0)]) func theNextStopIsNotNowWhileItIsFarAway(type: RouteType, minutes: Int) {
        var j = journey(current: 1, vLon: 19.0105, dest: 2)
        j.route.type = type
        let late = date("2026-09-25T12:36:30Z")
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: late)!
        #expect(abs(713 - m.metersToNextStop!) <= 10)
        #expect(m.minutesToNextStop == minutes)
    }
    @Test func stoppedAtCurrentStopShowsThatStop() {
        let j = journey(current: 1, vLon: 19.0102)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: SpeedReading(kmh: 1.0, source: SpeedSource.gps), sessionStartedAt: nil, now: now)!
        #expect(m.isStopped)
        #expect(m.nextStopName == "Stop B")
    }
    @Test func progressAndStopFractionsSpanFirstStopToDestination() {
        let j = journey(current: 1, vLon: 19.015, dest: 2)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: now)!
        #expect(m.stopFractions.map { ($0 * 100).rounded(.down) / 100 } == [0, 0.5, 1])
        #expect(abs((0.75) - (m.progress)) <= 0.02)
        #expect(m.passedStopCount == 2)
    }
    @Test func noGeometryFallsBackToStopIndexes() {
        let j = journey(current: 1, vLon: 19.015)
        let m = JourneyMetrics.compute(journey: j, geometry: nil, vehicleMeters: nil, speed: SpeedReading.none, sessionStartedAt: nil, now: now)!
        #expect(m.metersRemaining == nil)
        #expect(m.metersToNextStop == nil)
        #expect(abs((1 / 3) - (m.progress)) <= 0.001)
        #expect(m.stopFractions.count == 4)
    }
    @Test func elapsedMinutesFromSessionStart() {
        let j = journey(current: 1, vLon: 19.015)
        let m = JourneyMetrics.compute(
            journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: date("2026-09-25T10:54:00Z"), now: now
        )
        #expect(m?.elapsedMinutes == 96)
    }
    @Test func minutesNeverNegative() {
        let j = journey(current: 0, vLon: 19.005)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: now)!
        #expect(m.minutesToNextStop == 0) // B was due 12:28
    }
    @Test func passedStopsFollowVehiclePositionNotFeedIndex() {
        // Feed already names C, but the vehicle is still halfway between B and C.
        let j = journey(current: 2, vLon: 19.015)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: moving, sessionStartedAt: nil, now: now)!
        #expect(m.passedStopCount == 2)
        #expect(m.nextStopName == "Stop C")
    }
    @Test func stoppedJustShortOfNextStopShowsIt() {
        let j = journey(current: 1, vLon: 19.0196) // ~30 m before C
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: SpeedReading(kmh: 0.0, source: SpeedSource.gps), sessionStartedAt: nil, now: now)!
        #expect(m.isStopped)
        #expect(m.nextStopName == "Stop C")
    }
    @Test func theStopTheFeedNamesIsNotTheNextOneAndHidesTheOldEstimate() {
        let j = journey(current: 2, vLon: 19.0175) // ~190 m before C, which the feed says is reached
        let estimated = SpeedReading(kmh: 87.0, source: .estimated)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: estimated, sessionStartedAt: nil, now: now)!
        #expect(m.isAtStop)
        #expect(!m.isStopped)
        #expect(m.nextStopName == "Stop C")
        #expect(m.speed.kmh == nil)
    }
    @Test func aStopStillFarAheadIsTheNextOneWhateverTheFeedSays() {
        let j = journey(current: 2, vLon: 19.015) // ~375 m before C
        let estimated = SpeedReading(kmh: 40.0, source: .estimated)
        let m = JourneyMetrics.compute(journey: j, geometry: geo, vehicleMeters: geo.vehicleMeters(j), speed: estimated, sessionStartedAt: nil, now: now)!
        #expect(!m.isAtStop)
        #expect(m.speed.kmh == 40)
    }
}
