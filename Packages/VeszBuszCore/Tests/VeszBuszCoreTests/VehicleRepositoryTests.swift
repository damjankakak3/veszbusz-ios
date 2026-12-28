import Foundation
import Testing
@testable import VeszBuszCore

/// Vehicles, trips and lines as FUTÁR answers them.
@Suite struct VehicleRepositoryTests {
    private let server = FakeServer()
    private let now = Date().epochSeconds

    private var vehicles: VehicleRepository {
        VehicleRepository(
            futar: FutarClient(config: testConfig, transport: server),
            rail: ExtendedRailRepository(client: ExtendedRailClient(transport: server), store: MemoryStore())
        )
    }

    private static func ok(_ data: [String: Any]) -> HTTPResult { .json(["status": "OK", "code": 200, "text": "OK", "data": data]) }

    private static var references: [String: Any] { [
        "routes": [
            "BKK_7E": ["id": "BKK_7E", "shortName": "7E", "type": "BUS", "color": "009EE3"], "BKK_7": ["id": "BKK_7", "shortName": "7", "type": "BUS"],
            "BKK_M2": ["id": "BKK_M2", "shortName": "M2", "type": "SUBWAY", "color": "E41F18"], "BKK_47": ["id": "BKK_47", "shortName": "47", "type": "TRAM"],
            "BKK_7E2": ["id": "BKK_7E2", "shortName": "7E", "type": "BUS"], "BKK_MP52": ["id": "BKK_MP52", "shortName": "M2", "type": "BUS"],
        ],
        "trips": ["BKK_T": ["id": "BKK_T", "routeId": "BKK_7E", "tripHeadsign": "Kelenföld"]],
        "stops": [
            "BKK_F1": ["id": "BKK_F1", "name": "Blaha Lujza tér M", "lat": 47.497, "lon": 19.070, "routeIds": ["BKK_7E", "BKK_7", "BKK_M2", "BKK_47", "BKK_7E2"]],
            "BKK_F2": ["id": "BKK_F2", "name": "Astoria M", "lat": 47.494, "lon": 19.060, "routeIds": ["BKK_7E", "BKK_MP52"]],
            "BKK_F3": ["id": "BKK_F3", "name": "Ferenciek tere M", "lat": 47.493, "lon": 19.056],
        ],
    ] }

    /// Three stops, five minutes apart, the first at `start`.
    private static func trip(start: Int, vehicle: [String: Any]?) -> HTTPResult {
        var entry: [String: Any] = ["tripId": "BKK_T", "stopTimes": (0..<3).map {
            ["stopId": "BKK_F\($0 + 1)", "stopSequence": $0 * 10, "arrivalTime": start + $0 * 300, "departureTime": start + $0 * 300] as [String: Any]
        }]
        entry["vehicle"] = vehicle
        return ok(["entry": entry, "references": references])
    }

    private static func live(at stop: Int, status: String = "STOPPED_AT") -> [String: Any] {
        ["vehicleId": "BKK_1", "stopId": "BKK_F\(stop)", "stopSequence": (stop - 1) * 10, "status": status, "routeId": "BKK_7E",
         "location": ["lat": 47.495, "lon": 19.063], "lastUpdateTime": Date().epochSeconds, "licensePlate": "AAMH602"]
    }

    @Test func aTripBecomesAJourney() async throws {
        let now = now
        server.handler = { _ in Self.trip(start: now - 300, vehicle: Self.live(at: 2)) }
        let journey = try await vehicles.journey(tripId: "BKK_T", requireVehicle: true)
        #expect(journey.route.shortName == "7E")
        #expect(journey.stops.map(\.stop.name) == ["Blaha Lujza tér M", "Astoria M", "Ferenciek tere M"])
        #expect(journey.currentStopIndex == 1)
        #expect(journey.vehicle.licensePlate == "AAMH602")
        #expect(journey.vehicle.headsign == "Kelenföld")
    }

    /// Following needs a vehicle; looking at the trip does not.
    @Test func withoutAVehicleOnlyFollowingFails() async throws {
        let now = now
        server.handler = { _ in Self.trip(start: now + 600, vehicle: nil) }
        #expect(try await vehicles.journey(tripId: "BKK_T").vehicle.vehicleId == "ghost_BKK_T")
        await #expect(throws: APIError.self) { try await vehicles.journey(tripId: "BKK_T", requireVehicle: true) }
        #expect(try await vehicles.vehicle(tripId: "BKK_T") == nil)
    }

    @Test func aGapInTheFeedKeepsTheLastPlaceAsOld() async throws {
        let now = now
        server.handler = { _ in Self.trip(start: now - 300, vehicle: Self.live(at: 2)) }
        let vehicles = vehicles
        let seen = try await vehicles.journey(tripId: "BKK_T").settingDestination(2)
        server.handler = { _ in Self.trip(start: now - 300, vehicle: nil) }
        let after = try await vehicles.refresh(seen)
        #expect(after.vehicle.stale)
        #expect(after.vehicle.lat == 47.495)
        #expect(after.currentStopIndex == 1)
        #expect(after.destinationStopIndex == 2)
    }

    /// A second request would only double the wait.
    @Test func offlineAsksOnce() async {
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await vehicles.journey(tripId: "BKK_T") }
        #expect(server.requests.count == 1)
    }

    @Test func searchPutsTheExactLineFirst() async throws {
        server.handler = { _ in Self.ok(["entry": ["routeIds": ["BKK_47", "BKK_7E", "BKK_7", "BKK_gone"]], "references": Self.references]) }
        #expect(try await vehicles.searchRoutes(" 7 ").map(\.shortName) == ["7", "7E", "47"])
    }

    /// "4-6" is what everybody calls the two trams of the boulevard.
    @Test func twoNumbersMeanTwoLines() async throws {
        server.handler = { _ in Self.ok(["entry": ["routeIds": ["BKK_47", "BKK_7E", "BKK_7"]], "references": Self.references]) }
        #expect(try await vehicles.lines(numbered: "7-47").map(\.shortName) == ["7", "47"])
        #expect(try await vehicles.lines(numbered: "7").map(\.shortName) == ["7", "7E"])
        #expect(VehicleRepository.numbers(in: " 4/6 ") == ["4", "6"])
        #expect(VehicleRepository.numbers(in: "7e") == ["7E"])
        #expect(VehicleRepository.numbers(in: "ic-618") == ["IC-618"])
    }

    @Test func aLineListsItsWaysAndWhereToChange() async throws {
        server.handler = { _ in
            Self.ok(["entry": ["shortName": "7E", "variants": [
                ["headsign": "Kelenföld", "direction": "0", "stopIds": ["BKK_F1", "BKK_F2", "BKK_missing"]],
                ["headsign": "Telep", "direction": "1", "stopIds": ["BKK_F2", "BKK_F1"]],
                ["headsign": "Üres", "stopIds": [String]()],
            ]], "references": Self.references])
        }
        let line = try await vehicles.line("BKK_7E")
        #expect(line.route.shortName == "7E")
        #expect(line.patterns.map(\.headsign) == ["Kelenföld", "Telep"])
        #expect(line.patterns[0].stops.map(\.id) == ["BKK_F1", "BKK_F2"])
        // Neither itself nor a second id of the same line.
        #expect(Set(line.transfersByStop["BKK_F1"]?.map(\.shortName) ?? []) == ["7", "M2", "47"])
        #expect(line.transfersByStop["BKK_F1"]?.first?.shortName == "M2")
        // The bus that stands in for the metro is no metro.
        #expect(line.transfersByStop["BKK_F2"] == [])
    }

    @Test func nightLinesMayCarryALetter() {
        #expect(["900", "905A", "999"].allSatisfy(RouteColors.isNight))
        #expect(!["9", "90", "105", "1905", "H9", "", "M3"].contains(where: RouteColors.isNight))
    }

    @Test func anUnknownLineIsAnErrorNotAnEmptyPage() async {
        server.handler = { _ in .json(["status": "NOT_FOUND", "code": 404, "text": "x"]) }
        await #expect(throws: APIError.self) { try await vehicles.line("BKK_x") }
        await #expect(throws: APIError.self) { try await vehicles.vehicles(routeId: "BKK_x") }
    }

    @Test func stopTimesAreKeptForAMinute() async throws {
        let now = now
        server.handler = { _ in Self.trip(start: now, vehicle: Self.live(at: 1)) }
        let vehicles = vehicles
        let times = try await vehicles.tripStopTimes("BKK_T", departureAt: Date())
        #expect(times.map(\.stopSequence) == [0, 10, 20])
        #expect(times[2].scheduled == Date(epoch: now + 600))
        _ = try await vehicles.tripStopTimes("BKK_T", departureAt: Date())
        #expect(server.requests.count == 1)
        _ = try await vehicles.tripStopTimes("BKK_T", departureAt: Date(), force: true)
        #expect(server.requests.count == 2)
        #expect(try await vehicles.tripStopTimes("", departureAt: Date()).isEmpty)
    }
}
