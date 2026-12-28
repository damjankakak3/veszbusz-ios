import Foundation
import Testing
@testable import VeszBuszCore

private let t0 = Date(epoch: 1_790_000_000)
private func journey(stopCount: Int = 12, current: Int = 4, destination: Int? = 8, predictedDelaySec: Int? = 120, routeType: RouteType = RouteType.bus) -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(
        vehicleId: "BKK_V1", tripId: "T1", routeId: "BKK_0110",
        headsign: "Káposztásmegyer, Patak",
        lat: 47.55, lon: 19.14, scheduleDeviation: 60, licensePlate: "AAMH602"
    ),
    route: TransitRoute(id: "BKK_0110", shortName: "11", color: "#009EE3", type: routeType),
    tripId: "T1",
    stops: (0..<stopCount).map { i in
        JourneyStop(
            stop: TransitStop(id: "S\(i)", name: "Megálló \(i)", lat: 47.5 + Double(i) / 1000, lon: 19.1),
            sequence: i,
            scheduledArrival: Date(epoch: t0.epochSeconds + i * 90),
            predictedArrival: predictedDelaySec.map { Date(epoch: t0.epochSeconds + i * 90 + $0) }
        )
    },
    currentStopIndex: current,
    destinationStopIndex: destination
)
}

@Suite struct ShareSnapshotBuilderTests {
    @Test func windowKeepsTwoPassedStopsAndThreeAfterTheDestination() {
        let s = ShareSnapshotBuilder.single(journey(), boardingStopIndex: 1, now: t0)!
        let leg = s.legs.only
        #expect(leg.stops.map { $0.name } == (2...11).map { "Megálló \($0)" })
        #expect(leg.currentStopIndex == 2)
        #expect(leg.stops.prefix(3).map { $0.state } == ["passed", "passed", "current"])
        #expect(leg.stops[6].state == "destination")
        #expect(leg.stops[7].state == "upcoming")
    }
    @Test func finalCarriesDestinationEtaAndDelay() {
        let s = ShareSnapshotBuilder.single(journey(), boardingStopIndex: 1, now: t0)!
        #expect(s.final?.stopName == "Megálló 8")
        #expect(s.final?.delaySec == 120)
        #expect(s.final?.eta == Date(epoch: t0.epochSeconds + 8 * 90 + 120).isoString)
        #expect(s.legs.only.board == "Megálló 1")
        #expect(s.kind == "single")
        #expect(s.phase == "riding")
    }
    @Test func currentLegLeavesWhenTheVehicleDepartsTheBoardStop() {
        let base = journey()
        // Five minutes' dwell at the board stop, two minutes late.
        var dwelling = base
        dwelling.stops[1].plannedDeparture = Date(epoch: base.stops[1].scheduledArrival.epochSeconds + 300)
        let leg = ShareSnapshotBuilder.single(dwelling, boardingStopIndex: 1, now: t0)!.legs.only
        #expect(leg.departure == Date(epoch: t0.epochSeconds + 90 + 300 + 120).isoString)
    }
    @Test func overshootKeepsCurrentAndDestinationStops() {
        let leg = ShareSnapshotBuilder.single(
            journey(current: 9, destination: 4), boardingStopIndex: 1, now: t0
        )!.legs.only
        #expect(leg.stops.first { $0.state == "destination" }?.name == "Megálló 4")
        #expect(leg.stops[leg.currentStopIndex!].name == "Megálló 9")
        #expect(leg.stops[leg.currentStopIndex!].state == "current")
    }
    @Test func longOvershootStaysWithinServerLimitAndKeepsBothStops() {
        let leg = ShareSnapshotBuilder.single(
            journey(stopCount: 200, current: 190, destination: 4), boardingStopIndex: 1, now: t0
        )!.legs.only
        #expect(leg.stops.count == 150)
        #expect(leg.stops.first!.name == "Megálló 4")
        #expect(leg.stops[leg.currentStopIndex!].name == "Megálló 190")
    }
    @Test func overshootBoundaryDoesNotDuplicateDestination() {
        let leg = ShareSnapshotBuilder.single(
            journey(stopCount: 200, current: 152, destination: 4), boardingStopIndex: 1, now: t0
        )!.legs.only
        #expect(leg.stops.count { $0.state == "destination" } == 1)
        #expect(leg.stops[leg.currentStopIndex!].name == "Megálló 152")
    }
    @Test func withoutDestinationTheTerminusIsTheTargetAndVehicleDeviationIsTheDelay() {
        let s = ShareSnapshotBuilder.single(
            journey(destination: nil, predictedDelaySec: nil), boardingStopIndex: 0, now: t0
        )!
        #expect(s.final?.stopName == "Megálló 11")
        #expect(s.final?.delaySec == nil) // no lastUpdate: the deviation is not trustworthy
        #expect(s.legs.only.stops.last!.state == "destination")
    }
    @Test func hevIsSuburbanRailway() {
        let suburban = journey(routeType: .rail).with { $0.route.shortName = "H5" }
        let s = ShareSnapshotBuilder.single(suburban, boardingStopIndex: 0, now: t0)!
        #expect(s.legs.only.route.type == "SUBURBAN_RAILWAY")
    }
    @Test func serializedSnapshotNeverContainsLocationOrPlate() throws {
        let s = ShareSnapshotBuilder.single(journey(), boardingStopIndex: 1, now: t0)!
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        for forbidden in ["47.5", "19.1", "AAMH602", "BKK_V1", "lat", "lon"] {
            #expect(!(json.contains(forbidden)))
        }
    }
    @Test func endKeepsTheArrivalSnapshotAcrossSerialization() throws {
        let snapshot = ShareSnapshotBuilder.single(journey(), boardingStopIndex: 1, now: t0)!
        let end = ShareClient.EndRequest(reason: "arrived", snapshot: snapshot)
        #expect(try JSONDecoder().decode(ShareClient.EndRequest.self, from: JSONEncoder().encode(end)) == end)
    }
    @Test func emptyJourneyHasNoSnapshot() {
        #expect(ShareSnapshotBuilder.single(journey(stopCount: 0, current: 0, destination: nil), boardingStopIndex: 0, now: t0) == nil)
    }
}
