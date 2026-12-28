import Foundation
import Testing
@testable import VeszBuszCore

/// Our own server's answers, from planner to timetables outside Budapest.
@Suite struct BackendClientTests {
    private let server = FakeServer()

    private actor Tokens: TokenProvider {
        private var tokens: [String?]
        private(set) var forced: [Bool] = []
        init(_ tokens: [String?]) { self.tokens = tokens }
        func idToken(forceRefresh: Bool) async throws -> String? {
            forced.append(forceRefresh)
            return tokens.isEmpty ? nil : tokens.removeFirst()
        }
    }

    private func client(_ tokens: Tokens = Tokens([])) -> BackendClient {
        BackendClient(config: testConfig, transport: server, tokens: tokens)
    }

    // MARK: Signing in

    @Test func aStaleTokenGetsOneMoreTry() async throws {
        let tokens = Tokens(["old", "new"])
        server.handler = { $0.headers["authorization"] == "Bearer new" ? .json("{}") : .json("{}", status: 401) }
        try await client(tokens).deleteAccount()
        #expect(server.requests.map(\.method) == ["DELETE", "DELETE"])
        #expect(await tokens.forced == [false, true])
    }

    @Test func aRefusedTokenIsNotTriedForeverAndNobodySignedInSendsNothing() async {
        server.handler = { _ in .json("{}", status: 401) }
        await #expect(throws: APIError.http(401)) { try await client(Tokens(["a", "b", "c"])).deleteAccount() }
        #expect(server.requests.count == 2)
        await #expect(throws: APIError.notSignedIn) { try await client().deleteAccount() }
        #expect(server.requests.count == 2)
    }

    // MARK: Planner

    private static let plan = """
    {"origin":{"lat":47.5,"lon":19.05},"destination":{"stopId":"BKK_F2","stopName":"Kelenföld","lat":47.46,"lon":19.02},
     "generatedAt":1791200000000,"itineraries":[{"id":"a","durationSeconds":1500,"walkMeters":320,"transfers":0,
     "startTime":1791200100000,"endTime":1791201600000,"alertCount":1,"alertSummaries":["Terelés"],"legs":[
       {"mode":"WALK","isTransit":false,"from":{"name":"Itt"},"to":{"stopId":"BKK_F1","name":"Blaha"},"departure":1791200100000,"arrival":1791200400000,"durationSeconds":300,"distanceMeters":320},
       {"mode":"BUS","isTransit":true,"tripId":"BKK_T","routeShortName":"7E","routeColor":"#009EE3","from":{"stopId":"BKK_F1","name":"Blaha"},"to":{"stopId":"BKK_F2","name":"Kelenföld"},"departure":1791200460000,"arrival":1791201600000,"durationSeconds":1140,"stopCount":9,"intermediateStops":[{"stopId":"BKK_F9","name":"Astoria"}]}
     ]}]}
    """

    @Test func aPlanKeepsItsLegsAndTimes() async throws {
        server.handler = { _ in .json(Self.plan) }
        let plan = try await client().plan(from: GeoPt(lat: 47.5, lon: 19.05), to: "BKK_F2")
        let way = try #require(plan.itineraries.first)
        #expect(plan.destination.stopName == "Kelenföld")
        #expect(way.startTime == Date(epochMs: 1_791_200_100_000))
        #expect(way.legs.map(\.isTransit) == [false, true])
        #expect(way.transitLegs.first?.stopCount == 9)
        #expect(way.transitLegs.first?.intermediateStops.map(\.name) == ["Astoria"])
        #expect(way.alertSummaries == ["Terelés"])
        #expect(server.requests.first?.path == "/route?lat=47.5&lon=19.05&to=BKK_F2")
    }

    @Test func aPlanIsQuietAboutTheLiftsOfStationsItOnlyPasses() async throws {
        let lifts = #""alertCount":3,"alertSummaries":["Astoria állomás akadálymentesen nem érhető el","Kelenföld állomás akadálymentesen nem érhető el"]"#
        server.handler = { _ in .json(Self.plan.replacingOccurrences(of: #""alertCount":1,"alertSummaries":["Terelés"]"#, with: lifts)) }
        let way = try #require(try await client().plan(from: GeoPt(lat: 47.5, lon: 19.05), to: "BKK_F2").itineraries.first)
        #expect(way.alertSummaries == ["Kelenföld állomás akadálymentesen nem érhető el"])
        #expect(way.alertCount == 2)
    }

    @Test(arguments: [
        (#"{"code":"RATE_LIMITED"}"#, 429, "Túl sok kérés, várj egy percet."),
        (#"{"code":"DESTINATION_NOT_FOUND"}"#, 404, "A célmegálló nem található."),
        ("<html>", 502, "Szerverhiba (502), próbáld újra később."),
    ])
    func aFailedPlanSaysWhy(body: String, status: Int, message: String) async {
        server.handler = { _ in .json(body, status: status) }
        await #expect(throws: APIError.rejected(message)) { try await client().plan(from: GeoPt(lat: 47.5, lon: 19), to: "x") }
    }

    // MARK: Small answers

    @Test func noDelayHistoryIsNotAnError() async throws {
        server.handler = { _ in HTTPResult(status: 204, data: Data()) }
        #expect(try await client().delayStats(stopId: "BKK_F1#x") == nil)
        #expect(server.requests.first?.path.hasPrefix("/delays/stop/BKK_F1") == true)
        server.handler = { _ in .json("{}", status: 500) }
        await #expect(throws: APIError.http(500)) { try await client().delayStats(stopId: "BKK_F1") }
    }

    @Test func theConfigRequestSaysWhoAsksWithoutAToken() async throws {
        server.handler = { _ in .json(#"{"api2":"https://rail.test","unknown":1}"#) }
        #expect(try await client().remoteConfig(instanceId: "phone", signedIn: false).api2 == "https://rail.test")
        let headers = try #require(server.requests.first?.headers)
        #expect(headers["x-instance-id"] == "phone")
        #expect(headers["x-auth-state"] == "anonymous")
        #expect(headers["authorization"] == nil)
    }

    // MARK: Outside Budapest

    @Test func regionalStopsMergeTheirSources() async throws {
        server.handler = { _ in
            .json("""
            [{"global_stop_id":"v2:1","display_name":"Győr, autóbusz-állomás","city":"Győr","lat":47.68,"lon":17.63,
              "sources":[{"operator_name":" ","route_short_names":["11","22"]},{"operator_name":"Győri Volán","route_short_names":["22","CITY"]}]},
             {"global_stop_id":"v2:2","display_name":"Nincs adat"}]
            """)
        }
        let stops = try await client().searchRegionalStops("győr állomás")
        #expect(stops[0].routeShortNames == ["11", "22", "CITY"])
        #expect(stops[0].operatorName == "Győri Volán")
        #expect(stops[1].operatorName == "Volánbusz")
        #expect(server.requests.first?.path == "/transit/search?q=győr állomás" || server.requests.first?.path.contains("gy%C5%91r%20") == true)
    }

    @Test func regionalDeparturesPreferTheLiveTime() async throws {
        server.handler = { _ in
            .json("""
            {"stop_name":"Győr","data_type":"realtime","warnings":["Csak menetrend"],"arrivals":[
              {"route_short_name":"11","headsign":"Adyváros","scheduled_time":"2026-12-25T10:00:00Z","predicted_time":"2026-12-25T10:04:00Z","realtime":true,"trip_id":"t1"},
              {"route_short_name":"22","scheduled_time":"2026-12-25T10:10:00Z"},{"route_short_name":"x","scheduled_time":"?"}]}
            """)
        }
        let board = try await client().regionalArrivals("v2:1")
        #expect(board.dataType == .realtime)
        #expect(board.warning == "Csak menetrend")
        #expect(board.departures.map(\.isRealtime) == [true, false, false])
        #expect(board.departures[0].departureEpochMs == Date(iso: "2026-12-25T10:04:00Z")?.epochMs)
        #expect(board.departures[1].departureEpochMs == Date(iso: "2026-12-25T10:10:00Z")?.epochMs)
        #expect(board.departures[2].departureEpochMs == nil)
        server.handler = { _ in .json("{}") }
        #expect(try await client().regionalArrivals("v2:1").dataType == .unsupported)
    }

    @Test func tripsOutsideBudapestSurviveMissingFields() async throws {
        server.handler = { _ in .json(#"{"stops":[{"seq":1,"stop_id":"a","name":"A","lat":47.6,"lon":17.6,"departure_seconds":90000},{}]}"#) }
        let stops = try await client().regionalTrip("t")
        #expect(stops.map(\.departureSeconds) == [90_000, 0])
        #expect(stops[0].name == "A")
    }
}

/// From the phone's fixes to a ride or a stop, through the requests.
@Suite struct RideFinderRequestTests {
    private let server = FakeServer()

    private struct NoTokens: TokenProvider { func idToken(forceRefresh: Bool) async throws -> String? { nil } }

    private func finder() throws -> RideFinder {
        let futar = FutarClient(config: testConfig, transport: server), database = try Database(path: nil)
        let stops = StopRepository(
            futar: futar, backend: BackendClient(config: testConfig, transport: server, tokens: NoTokens()), database: database, store: MemoryStore()
        )
        let rail = ExtendedRailRepository(client: ExtendedRailClient(transport: server), store: MemoryStore())
        return RideFinder(stops: stops, vehicles: VehicleRepository(futar: futar, rail: rail))
    }

    private static func ok(_ data: [String: Any]) -> HTTPResult { .json(["status": "OK", "code": 200, "text": "OK", "data": data]) }

    private static func fix(_ accuracy: Double, north meters: Double = 0, at seconds: Int = 0) -> Fix {
        Fix(lat: 47.5 + meters / 111_195, lon: 19, accuracyMeters: accuracy, timeMs: (Date().epochSeconds + seconds) * 1000, speedMps: nil)
    }

    private static func radius(_ request: FakeServer.Request) -> Int? {
        request.path.components(separatedBy: "radius=").last.flatMap { Int($0.prefix { $0.isNumber }) }
    }

    @Test func aWeakPositionLooksAsFarAsItMayBeOff() async throws {
        server.handler = { request in
            guard request.path.contains("stops-for-location") else { return .json("[]") }
            return Self.ok(["list": (Self.radius(request) ?? 0) >= 800 ? [["id": "BKK_F1", "name": "Blaha", "lat": 47.505, "lon": 19.0]] : []])
        }
        let found = try await finder().stop(Self.fix(800))
        guard case .pick(let stops) = found else { return #expect(Bool(false), "\(found)") }
        #expect(stops.map(\.id) == ["BKK_F1"])
    }

    @Test func aGoodPositionWidensStepByStep() async throws {
        server.handler = { request in
            guard request.path.contains("stops-for-location") else { return .json("[]") }
            return Self.ok(["list": (Self.radius(request) ?? 0) >= 200 ? [["id": "BKK_F1", "name": "Blaha", "lat": 47.501, "lon": 19.0]] : []])
        }
        guard case .found(let stop) = try await finder().stop(Self.fix(8)) else { return #expect(Bool(false)) }
        #expect(stop.id == "BKK_F1")
    }

    /// A farther single vehicle is offered, never started.
    @Test func aFarVehicleIsForTheRiderToConfirm() async throws {
        server.handler = { request in
            guard request.path.contains("vehicles-for-location") || request.path.contains("onboard") else { return Self.ok(["list": [[String: Any]]()]) }
            return Self.ok(["list": [[
                "vehicleId": "BKK_1", "tripId": "BKK_T", "routeId": "BKK_R", "lastUpdateTime": Date().epochSeconds,
                "location": ["lat": 47.504, "lon": 19.0],
            ]], "references": ["routes": ["BKK_R": ["id": "BKK_R", "shortName": "7E", "type": "BUS"]]]])
        }
        let ride = try await finder().ride([Self.fix(8)]) { [] }
        guard case .pick(let vehicles, _) = ride else { return #expect(Bool(false), "\(ride)") }
        #expect(vehicles.map(\.vehicleId) == ["BKK_1"])
    }

    @Test func withoutAPositionThereIsNothingToFind() async throws {
        guard case .nothing = try await finder().ride([], moreFixes: { [] }) else { return #expect(Bool(false)) }
        #expect(server.requests.isEmpty)
    }
}
