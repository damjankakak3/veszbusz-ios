import Foundation
import Testing
@testable import VeszBuszCore

// A straight east-west line at 47.5N: 0.01 deg lon ~= 751 m there.
private func stop(_ id: String, _ lat: Double, _ lon: Double) -> JourneyStop {
    JourneyStop(
    stop: TransitStop(id: id, name: id, lat: lat, lon: lon),
    sequence: 0,
    scheduledArrival: date("2026-09-25T12:00:00Z")
)
}
private func journey(_ stops: [JourneyStop], current: Int, vLat: Double, vLon: Double) -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(vehicleId: "V", tripId: "T", routeId: "R", lat: vLat, lon: vLon),
    route: TransitRoute(id: "R", shortName: "7"),
    tripId: "T",
    stops: stops,
    currentStopIndex: current
)
}

@Suite struct RouteGeometryTests {
    @Test func lineLengthAndProjection() {
        let line = MeasuredLine(points: [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.02)])
        #expect(abs((1_502.0) - (line.lengthMeters)) <= 5.0)
        let p = line.project(GeoPt(lat: 47.5005, lon: 19.01))
        #expect(abs((751.0) - (p.metersAlong)) <= 5.0)
        #expect(abs((55.0) - (p.offsetMeters)) <= 3.0)
    }
    @Test func splitInterpolatesCutPoint() {
        let line = MeasuredLine(points: [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.02)])
        let (done, rest) = line.split(at: 751.0)
        #expect(done.count == 2)
        #expect(abs((19.01) - (done.last!.lon)) <= 1e-4)
        #expect(rest.first! == done.last!)
        #expect(abs((19.02) - (rest.last!.lon)) <= 1e-9)
    }
    @Test func buildsFromShapeAndProjectsStops() {
        let shape = [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.01), GeoPt(lat: 47.5, lon: 19.02)]
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5001, 19.01), stop("C", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: shape)!
        #expect(geo.usesShape)
        #expect(abs((0.0) - (geo.stopMeters[0])) <= 1.0)
        #expect(abs((751.0) - (geo.stopMeters[1])) <= 5.0)
        #expect(abs((1_502.0) - (geo.stopMeters[2])) <= 5.0)
    }
    @Test func buildsFromStopsWhenShapeMissing() {
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.01), stop("C", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        #expect(!(geo.usesShape))
        #expect(abs((1_502.0) - (geo.stopMeters[2])) <= 5.0)
    }
    @Test func returnsNullWhenFewerThanTwoValidPoints() {
        #expect(RouteGeometry.build(stops: [stop("A", 47.5, 19.0), stop("B", 0.0, 0.0)], shape: nil) == nil)
        #expect(RouteGeometry.build(stops: [], shape: []) == nil)
    }
    @Test func invalidStopInheritsPreviousMeters() {
        let stops = [stop("A", 47.5, 19.00), stop("X", 0.0, 0.0), stop("C", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.02)])!
        #expect(abs((geo.stopMeters[0]) - (geo.stopMeters[1])) <= 0.001)
        #expect(geo.stopMeters[2] > geo.stopMeters[1])
    }
    @Test func vehicleProjectionStaysInCurrentWindow() {
        // Out-and-back shape: east to 19.02, then back west along 47.5002.
        let shape = [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.02), GeoPt(lat: 47.5002, lon: 19.02), GeoPt(lat: 47.5002, lon: 19.00)]
        let stops = [
            stop("A", 47.5, 19.00), stop("B", 47.5, 19.02),
            stop("C", 47.5002, 19.01), stop("D", 47.5002, 19.00)
        ]
        let geo = RouteGeometry.build(stops: stops, shape: shape)!
        // Vehicle near 19.005 on the way BACK (between C and D): must land after C, not on the outbound leg.
        let meters = geo.vehicleMeters(journey(stops, current: 2, vLat: 47.5002, vLon: 19.005))
        #expect(meters != nil)
        #expect(meters! >= geo.stopMeters[2])
    }
    @Test func vehicleMetersNullForInvalidPosition() {
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        #expect(geo.vehicleMeters(journey(stops, current: 0, vLat: 0.0, vLon: 0.0)) == nil)
    }
    @Test func previousPositionKeepsVehicleSteadyWhenFeedIndexResets() {
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.01), stop("C", 47.5, 19.02), stop("D", 47.5, 19.03)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        let before = geo.vehicleMeters(journey(stops, current: 2, vLat: 47.5, vLon: 19.025))!
        // A full refresh without a stop id reports index 0; the position must not snap back.
        let after = geo.vehicleMeters(journey(stops, current: 0, vLat: 47.5, vLon: 19.026), previous: before)!
        #expect(after > before)
        #expect(abs((1_953.0) - (after)) <= 10.0)
    }
    @Test func previousPositionNeverMovesBackwards() {
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        let meters = geo.vehicleMeters(journey(stops, current: 0, vLat: 47.5, vLon: 19.0099), previous: 751.0)
        #expect(abs((751.0) - (meters!)) <= 0.001)
    }
    @Test func barePositionMatchesJourneyPosition() {
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.01), stop("C", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        let expected = geo.vehicleMeters(journey(stops, current: 1, vLat: 47.5, vLon: 19.012))!
        #expect(abs((expected) - (geo.vehicleMeters(GeoPt(lat: 47.5, lon: 19.012), currentStopIndex: 1)!)) <= 0.001)
        #expect(abs((1_200.0) - (geo.vehicleMeters(GeoPt(lat: 47.5, lon: 19.012), currentStopIndex: 1, previous: 1_200.0)!)) <= 0.001)
        #expect(geo.vehicleMeters(GeoPt(lat: 0.0, lon: 0.0), currentStopIndex: 1) == nil)
    }
    @Test func leadingFeedIndexDoesNotPullVehicleToNextStop() {
        // The feed names the stop the vehicle is heading to; the vehicle is still before $0.
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.01), stop("C", 47.5, 19.02)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        let meters = geo.vehicleMeters(journey(stops, current: 1, vLat: 47.5, vLon: 19.005))!
        #expect(abs((375.0) - (meters)) <= 5.0)
    }
    @Test func pointAndBearingAlongLine() {
        let line = MeasuredLine(points: [GeoPt(lat: 47.5, lon: 19.00), GeoPt(lat: 47.5, lon: 19.01), GeoPt(lat: 47.51, lon: 19.01)])
        #expect(abs((19.005) - (line.point(at: 375.5).lon)) <= 1e-4)
        #expect(abs((90) - (line.bearing(at: 100.0))) <= 0.5) // heading east
        #expect(abs((0) - (line.bearing(at: line.lengthMeters - 10))) <= 0.5) // then north
    }
    @Test func followSpanTakesLongerOfCurrentAndNextGap() {
        // Gaps: A-B 751 m, B-C 1502 m, C-D 751 m.
        let stops = [stop("A", 47.5, 19.00), stop("B", 47.5, 19.01), stop("C", 47.5, 19.03), stop("D", 47.5, 19.04)]
        let geo = RouteGeometry.build(stops: stops, shape: nil)!
        #expect(abs((1_502.0) - (geo.followSpanMeters(passedIndex: 0)!)) <= 10.0) // travelling A-B, B-C next
        #expect(abs((1_502.0) - (geo.followSpanMeters(passedIndex: 1)!)) <= 10.0)
        #expect(abs((751.0) - (geo.followSpanMeters(passedIndex: 2)!)) <= 10.0)
        #expect(abs((751.0) - (geo.followSpanMeters(passedIndex: 3)!)) <= 10.0) // at the terminus: last gap
    }
}
