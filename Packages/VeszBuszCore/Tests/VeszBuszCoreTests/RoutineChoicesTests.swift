import Foundation
import Testing
@testable import VeszBuszCore

/// The lines and stops offered while a routine is being put together.
@Suite struct RoutineChoicesTests {
    private let server = FakeServer()

    private struct NoTokens: TokenProvider { func idToken(forceRefresh: Bool) async throws -> String? { nil } }

    private func choices() throws -> RoutineChoices {
        let futar = FutarClient(config: testConfig, transport: server)
        let stops = StopRepository(
            futar: futar, backend: BackendClient(config: testConfig, transport: server, tokens: NoTokens()),
            database: try Database(path: nil), store: MemoryStore()
        )
        let rail = ExtendedRailRepository(client: ExtendedRailClient(transport: server), store: MemoryStore())
        let vehicles = VehicleRepository(futar: futar, rail: rail)
        return RoutineChoices(source: AppPresetSource(stops: stops, vehicles: vehicles), stops: stops, vehicles: vehicles)
    }

    private static func ok(_ data: [String: Any]) -> HTTPResult { .json(["status": "OK", "code": 200, "text": "OK", "data": data]) }

    private static func stop(_ number: Int) -> [String: Any] {
        ["id": "BKK_F\(number)", "name": "Megálló \(number)", "lat": 47.5 + Double(number) * 0.004, "lon": 19.05]
    }

    /// The 7 leaves soon, the 8E only runs in the morning.
    private static func answer(_ request: FakeServer.Request, noDropOff: Set<Int> = []) -> HTTPResult {
        let soon = Date().epochSeconds + 300
        let references: [String: Any] = [
            "routes": ["BKK_7": ["id": "BKK_7", "shortName": "7", "type": "BUS"], "BKK_8E": ["id": "BKK_8E", "shortName": "8E", "type": "BUS"]],
            "trips": ["BKK_T7": ["id": "BKK_T7", "routeId": "BKK_7"]],
            "stops": Dictionary(uniqueKeysWithValues: (1...4).map { ("BKK_F\($0)", stop($0)) }),
        ]
        if request.path.contains("arrivals-and-departures") {
            return ok(["entry": ["stopTimes": [
                ["tripId": "BKK_T7", "stopId": "BKK_F2", "arrivalTime": soon, "departureTime": soon, "stopHeadsign": "Kelenföld"],
            ]], "references": references])
        }
        if request.path.contains("trip-details") {
            return ok(["entry": ["tripId": "BKK_T7", "stopTimes": (1...4).map {
                ["stopId": "BKK_F\($0)", "stopSequence": $0, "arrivalTime": soon + ($0 - 2) * 120, "departureTime": soon + ($0 - 2) * 120, "dropOffAllowed": !noDropOff.contains($0)] as [String: Any]
            }], "references": references])
        }
        if request.path.contains("route-details") {
            return ok(["entry": ["id": "BKK_8E", "shortName": "8E", "variants": [
                ["headsign": "Kelenföld", "direction": "0", "stopIds": ["BKK_F1", "BKK_F2", "BKK_F4"]],
                ["headsign": "Telep", "direction": "1", "stopIds": ["BKK_F4", "BKK_F2", "BKK_F1"]],
            ]], "references": references])
        }
        return .json("[]")
    }

    private let board = PresetStopRef(stopId: "BKK_F2", name: "Megálló 2", lat: 47.508, lon: 19.05)

    @Test func stopsAheadComeFromTheNextTripOrFromTheLineItself() async throws {
        server.handler = { Self.answer($0) }
        let sections = await (try choices()).alights(from: board, on: [PresetRouteRef(shortName: "7", routeId: "BKK_7"), PresetRouteRef(shortName: "8E", routeId: "BKK_8E")])
        #expect(sections.map(\.title) == ["Kelenföld", "Telep"])
        let west = try #require(sections.first)
        // Only what lies ahead; the last stop is served by both lines.
        #expect(west.options.map(\.id) == ["BKK_F3", "BKK_F4"])
        #expect(west.options.map(\.servedByAll) == [false, true])
        #expect(west.options[1].routes == ["7", "8E"])
        #expect(sections[1].options.map(\.id) == ["BKK_F1"])
    }

    /// In the city a coach that leaves it only takes people on.
    @Test func whereNobodyMayGetOffIsNotOffered() async throws {
        server.handler = { Self.answer($0, noDropOff: [2, 3]) }
        let sections = await (try choices()).alights(from: board, on: [PresetRouteRef(shortName: "7", routeId: "BKK_7")])
        #expect(sections.first?.options.map(\.id) == ["BKK_F4"])
    }

    @Test func answersAreKeptWhileEditingAndFailuresAreNot() async throws {
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        let choices = try choices()
        let seven = [PresetRouteRef(shortName: "7", routeId: "BKK_7")]
        #expect(await choices.alights(from: board, on: seven).isEmpty)
        server.handler = { Self.answer($0) }
        #expect(await choices.alights(from: board, on: seven).count == 1)
        let asked = server.requests.count
        #expect(await choices.alights(from: board, on: seven).count == 1)
        #expect(server.requests.count == asked)
    }

    @Test func linesAtAStopIncludeTheOnesLeavingNow() async throws {
        server.handler = { Self.answer($0) }
        #expect(await (try choices()).routes(at: board).map(\.shortName) == ["7"])
    }
}
