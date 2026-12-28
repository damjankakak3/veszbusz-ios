import Foundation
import Testing
@testable import VeszBuszCore

private let now = Date(epoch: 1_791_200_100)
private let vehicle = RailVehicle(
    vehicleId: "1:945518150228",
    lat: 47.21, lon: 19.68, heading: 116.0, speed: 0.0,
    lastUpdated: 1_791_200_065,
    vehicleModel: "STADLER-KISS",
    uicCode: "945518150228",
    stopRelationship: RailVehicle.Relationship(stop: RailStop(gtfsId: "1:005510009_0", name: "Budai út")),
    trip: RailVehicle.Trip(gtfsId: "1:35050590", tripShortName: "2834 személyvonat", tripHeadsign: "Cegléd", serviceDate: "2026-10-05", route: RailRoute(longName: "S50", color: "00AFF0", textColor: "FFFFFF"))
)
private let day = 1_791_151_200
private func stopTime(_ id: String, _ name: String, _ at: Int, _ realtime: Int? = nil) -> RailTrip.Call {
    RailTrip.Call(
    stop: RailStop(gtfsId: id, name: name, lat: 47.0, lon: 19.0),
    scheduledArrival: at, realtimeArrival: realtime ?? at,
    scheduledDeparture: at, realtimeDeparture: realtime ?? at,
    realtime: realtime != nil, serviceDay: day
)
}
private let trip = RailTrip(
    gtfsId: "1:36103393",
    tripShortName: "246 CITADELLA InterCity",
    tripHeadsign: "Ljubljana",
    route: RailRoute(longName: "IC CITADELLA", color: "FEFEFE", textColor: "274F96"),
    stoptimesForDate: [
        stopTime("1:005501016_6", "Budapest-Déli", 32_400, 32_820),
        stopTime("1:005505074_0", "Őriszentpéter", 46_800, 48_720),
        stopTime("1:007943777_0", "Hodoš", 47_940),
        stopTime("1:007942300_0", "Ljubljana", 60_240)
    ],
    vehiclePositions: [
        RailVehicle(
            lat: 46.83, lon: 16.41, lastUpdated: 1_791_200_098, uicCode: "915504311738",
            stopRelationship: RailVehicle.Relationship(stop: RailStop(gtfsId: "1:007943777_0", name: "Hodoš"))
        )
    ],
    tripGeometry: RailTrip.Geometry(points: "_c|`HeybsB")
)
private func futarJourney(_ currentStopIndex: Int, live: Bool) -> OnboardJourney {
    OnboardJourney(
    vehicle: TrackedVehicle(
        vehicleId: "BKK_915504311738", tripId: "BKK_246_1", routeId: "BKK_IC",
        routeShortName: "IC", routeType: RouteType.rail, agencyId: "BKK_MAV",
        lat: live ? 47.0 : 0.0, lon: live ? 17.0 : 0.0, stale: !live
    ),
    route: TransitRoute(id: "BKK_IC", shortName: "IC", type: RouteType.rail, agencyId: "BKK_MAV"),
    tripId: "BKK_246_1",
    stops: [
        JourneyStop(stop: TransitStop(id: "BKK_005501016_6", name: "Budapest-Déli", lat: 47.5, lon: 19.02), sequence: 1, scheduledArrival: Date(epoch: day + 32_400)),
        JourneyStop(stop: TransitStop(id: "BKK_005505074_0", name: "Őriszentpéter", lat: 46.84, lon: 16.42), sequence: 2, scheduledArrival: Date(epoch: day + 46_800))
    ],
    currentStopIndex: currentStopIndex,
    encodedPolyline: "futar"
)
}

@Suite struct RailMapperTests {
    @Test func lineCodeFromRouteNameElseFromCategory() {
        #expect(RailMapper.lineCode(routeName: "IC CITADELLA", tripName: "246 CITADELLA InterCity") == "IC")
        #expect(RailMapper.lineCode(routeName: "S70", tripName: "2474 személyvonat") == "S70")
        #expect(RailMapper.lineCode(routeName: "IR87", tripName: "8741 InterRégió") == "IR87")
        #expect(RailMapper.lineCode(routeName: "Sz 6214/6219/6223", tripName: "6234 személyvonat") == "Sz")
        #expect(RailMapper.lineCode(routeName: "", tripName: "34115 személyvonat") == "Sz")
        #expect(RailMapper.lineCode(routeName: nil, tripName: "62 railjet xpress") == "rjx")
        #expect(RailMapper.lineCode(routeName: nil, tripName: "123 valami") == "V")
    }
    @Test func routeNameDropsTrainNumberLists() {
        #expect(RailMapper.routeName("IC CITADELLA") == "IC CITADELLA")
        #expect(RailMapper.routeName("Sz 6214/6219/6223/6225") == "")
    }
    @Test func whiteRouteColourFallsBackAndKnownLineWins() {
        let known = ["IC": LineColors(background: "#2E5EA8", text: "#FFFFFF")]
        #expect(RailMapper.colors("IC", RailRoute(color: "FEFEFE"), known: known) == LineColors(background: "#2E5EA8", text: "#FFFFFF"))
        #expect(RailMapper.colors("EC", RailRoute(color: "FEFEFE"), known: [:]) == LineColors(background: "#2E5EA8", text: "#FFFFFF"))
        #expect(RailMapper.colors("S70", RailRoute(color: "00aff0"), known: [:]) == LineColors(background: "#00AFF0", text: "#FFFFFF"))
    }
    @Test func runningNumberAndModelReadLikeOnTheUnit() {
        #expect(RailMapper.runningNumber("945514150115") == "415 011")
        #expect(RailMapper.runningNumber("915504311738") == "431 173")
        #expect(RailMapper.runningNumber("1234") == nil)
        #expect(RailMapper.prettyModel("STADLER-FLIRT") == "Stadler Flirt")
        #expect(RailMapper.prettyModel(" ") == nil)
    }
    @Test func dates() {
        #expect(RailMapper.compactDate("2026-10-05") == "20261005")
        #expect(RailMapper.compactDate("2026-10") == nil)
        #expect(RailMapper.dashedDate("20261005") == "2026-10-05")
    }
    @Test func liveTrainBecomesAListEntry() {
        let train = RailMapper.activeTrain(vehicle, now: now, known: [:])!
        #expect(train.vehicle.tripId == SecondaryTripId.make("1:35050590", serviceDate: "20261005"))
        #expect(train.isSecondary)
        #expect(train.trainNumber == "2834")
        #expect(train.shortName == "S50")
        #expect(train.group == TrainGroup.suburban)
        #expect(train.vehicle.vehicleId == "BKK_945518150228")
        #expect(train.readablePlate == "815 022")
        #expect(train.model == "Stadler Kiss")
        #expect(train.vehicle.closestStopName == "Budai út")
        #expect(train.vehicle.isTrain)
        #expect(!(train.vehicle.stale))
    }
    @Test func entryWithoutTripOrDateIsSkipped() {
        #expect(RailMapper.activeTrain(vehicle.with { $0.trip = nil }, now: now, known: [:]) == nil)
        #expect(RailMapper.activeTrain(vehicle.with { $0.trip = vehicle.trip!.with { $0.serviceDate = nil } }, now: now, known: [:]) == nil)
    }
    @Test func stopRowsUseServiceDayAndRealtimeOnlyWhenLive() {
        let rows = RailMapper.stopRows(trip)
        #expect(rows[0].scheduled == Date(epoch: day + 32_400))
        #expect(rows[0].delaySeconds == 420)
        #expect(rows[2].predicted == nil)
        #expect(RailMapper.place(trip, rows, now: now) == TrainPlace(stop: 2, approaching: false))
    }
    @Test func journeyFollowsTheVehicleAndKeepsTheDestination() {
        let tripId = SecondaryTripId.make("1:36103393", serviceDate: "20261005")
        let first = RailMapper.journey(trip, tripId: tripId, previous: nil, now: now, known: [:])!
        #expect(first.currentStopIndex == 2)
        #expect(first.stops[1].status == JourneyStopStatus.passed)
        #expect(first.stops[2].status == JourneyStopStatus.current)
        #expect(first.route.isTrain)
        #expect(first.encodedPolyline == "_c|`HeybsB")
        #expect(first.vehicle.vehicleId == "BKK_915504311738")

        let withDestination = first.with { $0.destinationStopIndex = 3 }
        let refreshed = RailMapper.journey(trip, tripId: tripId, previous: withDestination, now: now, known: [:])!
        #expect(refreshed.destinationStopIndex == 3)
        #expect(refreshed.stops[3].status == JourneyStopStatus.destination)
        #expect(refreshed.estimatedArrivalAtDestination != nil)
    }
    @Test func missingPositionKeepsTheLastOneButMarksItStale() {
        let tripId = SecondaryTripId.make("1:36103393", serviceDate: "20261005")
        let first = RailMapper.journey(trip, tripId: tripId, previous: nil, now: now, known: [:])!
        let blind = RailMapper.journey(trip.with { $0.vehiclePositions = [] }, tripId: tripId, previous: first, now: now, known: [:])!
        #expect(blind.vehicle.stale)
        #expect(abs((first.vehicle.lat) - (blind.vehicle.lat)) <= 0.0)
        #expect(blind.currentStopIndex == first.currentStopIndex)
        #expect(RailMapper.journey(trip.with { $0.vehiclePositions = [] }, tripId: tripId, previous: nil, now: now, known: [:]) == nil)
    }

    // FUTÁR's view of the same train: the Hungarian part only, ending at the border.
    @Test func trainAbroadIsFollowedPastTheBorder() {
        let extended = RailMapper.extend(futarJourney(1, live: false), with: trip, previous: nil, now: now)!
        #expect(extended.stops.map { $0.stop.name } == ["Budapest-Déli", "Őriszentpéter", "Hodoš", "Ljubljana"])
        #expect(extended.stops.map { $0.isExtension } == [false, false, true, true])
        #expect(extended.stops[1].stop.id == "BKK_005505074_0")
        #expect(extended.stops.map { $0.sequence } == [1, 2, 3, 4])
        #expect(extended.currentStopIndex == 2)
        #expect(extended.stops[2].status == JourneyStopStatus.current)
        #expect(abs((46.83) - (extended.vehicle.lat)) <= 0.0)
        #expect(!(extended.vehicle.stale))
        #expect(extended.vehicle.vehicleId == "BKK_915504311738")
        #expect(extended.encodedPolyline == "_c|`HeybsB")
    }
    @Test func inHungaryFutarKeepsThePosition() {
        let home = trip.with { $0.vehiclePositions = [
                trip.vehiclePositions!.first!.with { $0.lat = 47.4; $0.lon = 19.0; $0.stopRelationship = RailVehicle.Relationship(stop: RailStop(gtfsId: "1:005501016_6", name: "Budapest-Déli")) }
            ] }
        let extended = RailMapper.extend(futarJourney(1, live: true), with: home, previous: nil, now: now)!
        #expect(extended.currentStopIndex == 1)
        #expect(abs((47.0) - (extended.vehicle.lat)) <= 0.0)
    }
    @Test func stopsBeforeTheBorderComeFirstAndTheDestinationFollowsItsStop() {
        // Ljubljana → Budapest: FUTÁR starts at the border.
        let inbound = trip.with { $0.stoptimesForDate = Array(trip.stoptimesForDate!.reversed()) }
        var futar = futarJourney(0, live: false)
        futar.stops = futar.stops.reversed().enumerated().map { i, stop in stop.with { $0.sequence = i + 1 } }
        let first = RailMapper.extend(futar, with: inbound, previous: nil, now: now)!
        #expect(first.stops.map { $0.stop.name } == ["Ljubljana", "Hodoš", "Őriszentpéter", "Budapest-Déli"])
        #expect(first.stops.map { $0.sequence } == [-1, 0, 1, 2])
        #expect(first.currentStopIndex == 1)

        let withDestination = first.with { $0.destinationStopIndex = 3 }
        let refreshed = RailMapper.extend(futar, with: inbound, previous: withDestination, now: now)!
        #expect(refreshed.destinationStopIndex == 3)
        #expect(refreshed.stops[3].status == JourneyStopStatus.destination)
    }
    @Test func nothingToAddWhenBothCoverTheSameStops() {
        let same = trip.with { $0.stoptimesForDate = Array(trip.stoptimesForDate!.prefix(2)) }
        #expect(RailMapper.extend(futarJourney(1, live: true), with: same, previous: nil, now: now) == nil)
        let unrelated = trip.with { $0.stoptimesForDate = Array(trip.stoptimesForDate!.dropFirst(2)) }
        #expect(RailMapper.extend(futarJourney(1, live: true), with: unrelated, previous: nil, now: now) == nil)
    }
}
