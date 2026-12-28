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
private func journey() -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(vehicleId: "ghost_T", tripId: "T", routeId: "volan_44", lat: 0.0, lon: 0.0),
    route: TransitRoute(id: "volan_44", shortName: "44"),
    tripId: "T",
    stops: stops,
    currentStopIndex: 0
)
}
private func dwellingStops() -> [JourneyStop] {
    var out = Array(stops.prefix(3))
    out[1].plannedDeparture = Date(epoch: t0 + 720)
    out[2].scheduledArrival = Date(epoch: t0 + 1920)
    out[2].plannedDeparture = Date(epoch: t0 + 1920)
    return out
}
private let loopStops = [
    GeoPt(lat: lat, lon: 19.0), GeoPt(lat: lat, lon: 19.01), GeoPt(lat: lat + 0.005, lon: 19.01),
    GeoPt(lat: lat + 0.005, lon: 19.0), GeoPt(lat: lat + 0.0003, lon: 19.0)
].enumerated().map { i, p in
    JourneyStop(
        stop: TransitStop(id: "L\(i)", name: "Loop \(i)", lat: p.lat, lon: p.lon),
        sequence: i,
        scheduledArrival: Date(epoch: t0 + i * 120)
    )
}

@Suite struct ScheduleRideTests {
    @Test func timetableInterpolatesBothWays() {
        #expect(abs((Double(t0) + 60.0) - (timetable.dueTime(at: 375.5))) <= 1.0)
        #expect(abs((375.5) - (timetable.dueMeters(at: Double(t0) + 60.0))) <= 3.0)
        #expect(abs((Double(t0)) - (timetable.dueTime(at: -50.0))) <= 0.0)
        #expect(abs((timetable.stopMeters(4)) - (timetable.dueMeters(at: Double(t0) + 10_000.0))) <= 0.0)
    }
    @Test func timetableStaysAtStopBetweenArrivalAndDeparture() {
        let table = TripTimetable.create(stops: dwellingStops(), shape: nil)!
        #expect(table.due(at: 1) == t0 + 120)
        #expect(table.departure(at: 1) == t0 + 720)
        [120.0, 420.0, 720.0].forEach { seconds in
            #expect(abs((table.stopMeters(1)) - (table.dueMeters(at: Double(t0) + seconds))) <= 0.01)
        }
        let halfway = (table.stopMeters(1) + table.stopMeters(2)) / 2
        #expect(abs((Double(t0) + 1320.0) - (table.dueTime(at: halfway))) <= 0.01)
        #expect(abs((halfway) - (table.dueMeters(at: Double(t0) + 1320.0))) <= 0.01)
    }
    @Test func scheduledDwellDoesNotCreateDelayFromPhoneFixes() {
        let table = TripTimetable.create(stops: dwellingStops(), shape: nil)!
        var estimator = ScheduleRideEstimator(timetable: table, boardIndex: 0, alightIndex: 2, initialDelaySeconds: 0)
        for t in [400, 410, 420] { _ = estimator.offer(fix(752.0, t)) }
        #expect(estimator.delaySeconds == 0)
        let out = estimator.apply(to: journey().with { $0.stops = dwellingStops() }, nowMs: (t0 + 420) * 1000)
        #expect(out.estimatedArrivalAtDestination!.epochSeconds == t0 + 1920)
        #expect(out.stops[1].effectiveDeparture.epochSeconds == t0 + 720)
    }
    @Test func scheduledDwellPreservesKnownDelayUntilDeparture() {
        let table = TripTimetable.create(stops: dwellingStops(), shape: nil)!
        var estimator = ScheduleRideEstimator(timetable: table, boardIndex: 1, alightIndex: 2, initialDelaySeconds: 120)
        for t in [800, 810, 820] { _ = estimator.offer(fix(752.0, t)) }
        #expect(estimator.delaySeconds == 120)
        let out = estimator.apply(to: journey().with { $0.stops = dwellingStops() }, nowMs: (t0 + 820) * 1000)
        #expect(out.estimatedArrivalAtDestination!.epochSeconds == t0 + 2040)
        #expect(out.stops[1].effectiveDeparture.epochSeconds == t0 + 840)
    }
    @Test func waitingPastScheduledDepartureAddsOnlyActualDelay() {
        let table = TripTimetable.create(stops: dwellingStops(), shape: nil)!
        var estimator = ScheduleRideEstimator(timetable: table, boardIndex: 1, alightIndex: 2, initialDelaySeconds: 0)
        for t in [840, 850, 860] { _ = estimator.offer(fix(752.0, t)) }
        #expect(estimator.delaySeconds == 130)
    }
    @Test func timetableNeedsRealTimes() {
        let broken = stops.enumerated().map { i, s in i == 2 ? s.with { $0.scheduledArrival = Date(epoch: 0) } : s }
        #expect(TripTimetable.create(stops: broken, shape: nil) == nil)
    }
    @Test func withoutFixesTheTimetableAndDelayDriveThePosition() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 60)
        // Two minutes after T0, one minute late: halfway to stop 1.
        #expect(abs((375.0) - (estimator.position(atMs: (t0 + 120) * 1000))) <= 10.0)
        #expect(estimator.currentStopIndex(10.0) == 0)
        #expect(estimator.currentStopIndex(375.0) == 0) // Android counts the stop ahead
        #expect(estimator.currentStopIndex(720.0) == 1)
    }
    @Test func aStopWithoutAPlaceAfterTheAlightingOneIsNotReached() {
        var unplaced = stops
        unplaced[3].stop.lat = 0
        unplaced[3].stop.lon = 0
        let table = TripTimetable.create(stops: unplaced, shape: nil)!
        let estimator = ScheduleRideEstimator(timetable: table, boardIndex: 0, alightIndex: 2, initialDelaySeconds: 0)
        #expect(estimator.currentStopIndex(table.stopMeters(2)) == 2)
    }
    @Test func standingStillWhileDueFurtherReadsAsDelay() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        // Stuck at stop 1 (751 m, due at +120 s) from +180 s on.
        for t in [180, 190, 200, 210] { _ = estimator.offer(fix(752.0, t)) }
        // The median of the last fixes: 60...90 s behind, and growing.
        #expect(abs(estimator.delaySeconds - 80) <= 5)
    }
    @Test func movingAheadOfTheTimetableReadsAsEarly() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 120)
        // At 1502 m (due +240 s) by +200 s, still going.
        _ = estimator.offer(fix(1350.0, 180))
        _ = estimator.offer(fix(1430.0, 190))
        _ = estimator.offer(fix(1502.0, 200))
        #expect(abs(estimator.delaySeconds + 40) <= 10)
    }
    @Test func aSingleJumpIsIgnored() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        _ = estimator.offer(fix(700.0, 110))
        _ = estimator.offer(fix(740.0, 115))
        // Teleports 1.5 km ahead for one fix, then back on track.
        _ = estimator.offer(fix(2250.0, 120))
        _ = estimator.offer(fix(760.0, 125))
        _ = estimator.offer(fix(780.0, 130))
        _ = estimator.offer(fix(800.0, 140))
        // The real fixes agree on about on time, the jump never counted.
        #expect(abs(estimator.delaySeconds - 10) <= 25)
        #expect(estimator.position(atMs: (t0 + 140) * 1000) < 1_200.0)
    }
    @Test func vagueOrOffLineFixesChangeNothing() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        for t in [180, 190, 200] { _ = estimator.offer(fix(751.0, t, accuracy: 80)) }
        #expect(estimator.delaySeconds == 0)
        // 0.001 deg lat ~= 110 m off the line.
        for t in [210, 220, 230] { _ = estimator.offer(fix(751.0, t, offsetLat: 0.001)) }
        #expect(estimator.delaySeconds == 0)
    }
    @Test func laterCorrectionsAreRateLimited() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        for t in [120, 130, 140] { _ = estimator.offer(fix(752.0, t)) }
        let first = estimator.delaySeconds
        #expect(abs(first - 10) <= 2)
        // Half a minute later a consistent run claims the bus is 1.3 km further
        // on (almost 3 minutes early): a bus cannot make up time that fast.
        for t in [160, 165, 170] { _ = estimator.offer(fix(2000.0 + Double(t - 160) * 10.0, t)) }
        #expect(estimator.delaySeconds == first - 30 / 2 - 60)
    }
    @Test func arrivalNeedsTheTimetableOrThePhoneAtTheStop() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 2, initialDelaySeconds: 0)
        let alight = GeoPt(lat: lat, lon: 19.02)
        // Due at stop 2 at +240 s; nothing says otherwise.
        #expect(estimator.reachedAlight(fix: nil, alight: alight, nowMs: (t0 + 200) * 1000) == false)
        #expect(estimator.reachedAlight(fix: nil, alight: alight, nowMs: (t0 + 240) * 1000) == true)
    }
    @Test func aFreshFixFarBeforeTheStopHoldsArrivalBack() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 2, initialDelaySeconds: 0)
        let alight = GeoPt(lat: lat, lon: 19.02)
        let behind = fix(900.0, 250)
        #expect(estimator.reachedAlight(fix: behind, alight: alight, nowMs: (t0 + 250) * 1000) == false)
        let atStop = fix(1480.0, 150)
        #expect(estimator.reachedAlight(fix: atStop, alight: alight, nowMs: (t0 + 150) * 1000) == true)
    }
    @Test func passingTheAlightStopEarlierOnTheLineIsNotArrival() {
        let loop = TripTimetable.create(stops: loopStops, shape: nil)!
        var estimator = ScheduleRideEstimator(timetable: loop, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        let alight = GeoPt(lat: lat + 0.0003, lon: 19.0)
        // Just boarded, 20 m from the board stop: near the alight stop, but the whole loop is ahead.
        let boarding = Fix(lat: lat, lon: 19.0 + 20 / metersPerDegLon, accuracyMeters: 10, timeMs: (t0 + 10) * 1000, speedMps: nil)
        #expect(estimator.reachedAlight(fix: boarding, alight: alight, nowMs: (t0 + 10) * 1000) == false)
        let arriving = Fix(lat: lat + 0.0003, lon: 19.0, accuracyMeters: 10, timeMs: (t0 + 480) * 1000, speedMps: nil)
        #expect(estimator.reachedAlight(fix: arriving, alight: alight, nowMs: (t0 + 480) * 1000) == true)
    }
    @Test func positionStopsAtTheAlightStop() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 2, initialDelaySeconds: 0)
        #expect(abs((timetable.stopMeters(2)) - (estimator.position(atMs: (t0 + 1_000) * 1000))) <= 0.5)
    }
    @Test func applyFillsPredictionsAndStates() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 3, initialDelaySeconds: 120)
        let out = estimator.apply(to: journey(), nowMs: (t0 + 240) * 1000)
        #expect(out.scheduleOnly)
        #expect(out.destinationStopIndex == 3)
        #expect(out.currentStopIndex == 1)
        #expect(out.stops[3].predictedArrival!.epochSeconds == t0 + 3 * 120 + 120)
        #expect(out.vehicle.scheduleDeviation == 120)
        #expect(out.estimatedArrivalAtDestination!.epochSeconds == t0 + 480)
    }
    @Test func boardingNeedsAForwardTraceOnTheLinePastTheStop() {
        let riding = [fix(60.0, 10), fix(140.0, 16), fix(230.0, 22)]
        #expect(abs((230.0) - (ScheduleBoarding.riddenMeters(timetable, boardIndex: 0, fixes: riding)!)) <= 5.0)

        let tooClose = [fix(20.0, 10), fix(60.0, 16), fix(100.0, 22)]
        #expect(ScheduleBoarding.riddenMeters(timetable, boardIndex: 0, fixes: tooClose) == nil)

        let backwards = [fix(400.0, 10), fix(300.0, 16), fix(200.0, 22)]
        #expect(ScheduleBoarding.riddenMeters(timetable, boardIndex: 0, fixes: backwards) == nil)

        let offLine = [fix(60.0, 10, offsetLat: 0.002), fix(140.0, 16, offsetLat: 0.002), fix(230.0, 22, offsetLat: 0.002)]
        #expect(ScheduleBoarding.riddenMeters(timetable, boardIndex: 0, fixes: offLine) == nil)

        #expect(ScheduleBoarding.riddenMeters(timetable, boardIndex: 0, fixes: Array(riding.prefix(2))) == nil)
    }
    @Test func spanOnTripFindsBoardAndAlight() {
        let board = PresetStopRef(stopId: "S1", name: "Stop 1", lat: lat, lon: 19.01)
        let alight = PresetStopRef(stopId: "S3", name: "Stop 3", lat: lat, lon: 19.03)
        let leg = PresetLeg(
            id: "l", boardStop: board, alightStop: alight, allowedRoutes: [PresetRouteRef(shortName: "44", routeId: "volan_44")]
        )
        let span = RoutineMatching.spanOnTrip([leg], routeId: "volan_44", shortName: "44", tripStops: stops.map { $0.stop })
        #expect(span?.boardIndex == 1)
        #expect(span?.alightIndex == 3)
        #expect(RoutineMatching.spanOnTrip([leg], routeId: "BKK_0110", shortName: "11", tripStops: stops.map { $0.stop }) == nil)
    }
    @Test func repeatedBoardStopUsesSelectedOccurrenceAndRejectsInvalidAnchor() {
        let board = PresetStopRef(stopId: "S1", name: "Stop 1", lat: lat, lon: 19.01)
        let alight = PresetStopRef(stopId: "S3", name: "Stop 3", lat: lat, lon: 19.03)
        let leg = PresetLeg(
            id: "l", boardStop: board, alightStop: alight, allowedRoutes: [PresetRouteRef(shortName: "44", routeId: "volan_44")]
        )
        let loop = [stops[1].stop, stops[3].stop, stops[1].stop, stops[3].stop]
        let span = RoutineMatching.spanOnTrip([leg], routeId: "volan_44", shortName: "44", tripStops: loop, boardIndex: 2)!
        #expect(span.boardIndex == 2)
        #expect(span.alightIndex == 3)
        #expect(RoutineMatching.spanOnTrip([leg], routeId: "volan_44", shortName: "44", tripStops: loop, boardIndex: -1) == nil)
        #expect(RoutineMatching.spanOnTrip([leg], routeId: "volan_44", shortName: "44", tripStops: loop, boardIndex: 1) == nil)
    }
    @Test func retargetMovesAlight() {
        var estimator = ScheduleRideEstimator(timetable: timetable, boardIndex: 0, alightIndex: 4, initialDelaySeconds: 0)
        estimator.retarget(2)
        #expect(estimator.alightIndex == 2)
        let out = estimator.apply(to: journey(), nowMs: (t0 + 10_000) * 1000)
        #expect(out.destinationStopIndex == 2)
        #expect(out.currentStopIndex <= 2)
        #expect(abs((timetable.stopMeters(2)) - (estimator.position(atMs: (t0 + 10_000) * 1000))) <= 1.0)
    }
}
