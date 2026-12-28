import Foundation
import Testing
@testable import VeszBuszCore

/// Trains from FUTÁR and from the extended source, down to the requests.
@Suite struct TrainRepositoryTests {
    private let server = FakeServer()
    private let store = MemoryStore()
    private let now = Date().epochSeconds

    /// Without an address the extended source is off.
    private func repository(rail url: String? = nil) -> TrainRepository {
        let rail = ExtendedRailRepository(client: ExtendedRailClient(transport: server, url: url), store: store)
        return TrainRepository(futar: FutarClient(config: testConfig, transport: server), rail: rail)
    }

    private static func ok(_ data: [String: Any]) -> HTTPResult { .json(["status": "OK", "code": 200, "text": "OK", "data": data]) }

    private static func vehicle(_ trip: String, route: String, id: String, stop: Int = 2, status: String = "STOPPED_AT") -> [String: Any] {
        ["vehicleId": id, "tripId": trip, "routeId": route, "stopId": "BKK_S\(stop)", "stopSequence": stop, "status": status,
         "location": ["lat": 47.5, "lon": 19.0], "lastUpdateTime": Date().epochSeconds, "serviceDate": "20261225", "model": " FLIRT "]
    }

    private static var references: [String: Any] { [
        "routes": [
            "BKK_S70": ["id": "BKK_S70", "shortName": "S70", "description": "Budapest - Vác", "type": "RAIL", "color": "00AFF0", "textColor": "FFFFFF", "agencyId": "BKK_MAV"],
            "BKK_S99": ["id": "BKK_S99", "shortName": "S99", "type": "RAIL", "agencyId": "BKK_MAV"],
            "BKK_H8": ["id": "BKK_H8", "shortName": "H8", "type": "SUBURBAN_RAILWAY", "agencyId": "BKK_HEV"],
        ],
        "stops": [
            "BKK_S1": ["id": "BKK_S1", "name": "Budapest-Nyugati", "type": "RAIL"], "BKK_S2": ["id": "BKK_S2", "name": "Dunakeszi", "type": "RAIL"],
            "BKK_S3": ["id": "BKK_S3", "name": "Vác", "type": "RAIL"], "BKK_H": ["id": "BKK_H", "name": "Vác utca", "type": "BUS"],
        ],
    ] }

    /// Three stops: ten minutes ago, now, in twenty minutes; three minutes late.
    private func trip(vehicle: [String: Any]?) -> [String: Any] {
        let calls = [-600, 0, 1200].enumerated().map { index, offset in
            ["stopId": "BKK_S\(index + 1)", "stopSequence": index + 1, "arrivalTime": now + offset, "departureTime": now + offset + 60,
             "predictedArrivalTime": now + offset + 180, "predictedDepartureTime": now + offset + 240] as [String: Any]
        }
        var entry: [String: Any] = ["tripId": "BKK_2474_1", "stopTimes": calls]
        entry["vehicle"] = vehicle
        return ["entry": entry, "references": Self.references]
    }

    private var train: ActiveTrain {
        ActiveTrain(vehicle: TrackedVehicle(vehicleId: "BKK_1", tripId: "BKK_2474_1", routeId: "BKK_S70", routeShortName: "S70", lat: 47.5, lon: 19), serviceDate: "20261225")
    }

    // MARK: The list

    @Test func listsTrainsOfKnownAndDiscoveredLinesOnce() async throws {
        server.handler = { request in
            if request.path.contains("search.json") {
                return Self.ok(["entry": ["routeIds": ["BKK_S99", "BKK_H8"]], "references": Self.references])
            }
            // Every chunk repeats the same two trains.
            return Self.ok(["list": [
                Self.vehicle("BKK_2474_1", route: "BKK_S70", id: "BKK_1"), Self.vehicle("BKK_9_1", route: "BKK_S99", id: "BKK_2"),
                Self.vehicle("", route: "BKK_S70", id: "BKK_3"),
            ], "references": Self.references])
        }
        let trains = repository()
        let found = try await trains.activeTrains()
        #expect(Set(found.map(\.id)) == ["BKK_2474_1", "BKK_9_1"])
        let first = try #require(found.first { $0.shortName == "S70" })
        #expect(first.trainNumber == "2474")
        #expect(first.model == "FLIRT")
        #expect(first.routeDescription == "Budapest - Vác")
        let asked = server.requests.filter { $0.path.contains("vehicles-for-route") }
        #expect(asked.allSatisfy { $0.path.components(separatedBy: "routeId=").count <= 21 }) // FUTÁR refuses long lists
        #expect(asked.contains { $0.path.contains("routeId=BKK_S99") })
        #expect(!asked.contains { $0.path.contains("BKK_H8") }) // HÉV is not a train here
        #expect(await trains.knownShortNames.isSuperset(of: ["IC", "S70", "S99"]))
        _ = try await trains.activeTrains()
        #expect(server.requests.count { $0.path.contains("search.json") } == TrainCatalog.discoveryQueries.count)
    }

    @Test func oneFailedChunkDoesNotEmptyTheListAndAllFailedIsAnError() async throws {
        server.handler = { request in
            if request.path.contains("search.json") { throw URLError(.timedOut) }
            if request.path.contains("routeId=BKK_IC&") { return .json("{}", status: 502) }
            return Self.ok(["list": [Self.vehicle("BKK_2474_1", route: "BKK_S70", id: "BKK_1")], "references": Self.references])
        }
        #expect(try await repository().activeTrains().map(\.id) == ["BKK_2474_1"])
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await repository().activeTrains() }
        server.handler = { _ in .json(["status": "ERROR", "code": 500, "text": "x"]) }
        await #expect(throws: APIError.self) { try await repository().activeTrains() }
    }

    // MARK: One train

    @Test func detailPlacesTheTrainAndTellsItsDelay() async throws {
        let answer = trip(vehicle: Self.vehicle("BKK_2474_1", route: "BKK_S70", id: "BKK_1"))
        let body = try JSONSerialization.data(withJSONObject: ["status": "OK", "code": 200, "text": "OK", "data": answer])
        server.handler = { _ in HTTPResult(status: 200, data: body) }
        let detail = try #require(await repository().detail(train))
        #expect(detail.stops.map(\.state) == [.passed, .current, .upcoming])
        #expect(detail.currentStopName == "Dunakeszi")
        #expect(!detail.approachesStop)
        #expect(detail.delaySeconds == 180)
        // Departure on the way, arrival at the terminus.
        #expect(detail.stops[1].scheduled == Date(epoch: now + 60))
        #expect(detail.stops[2].scheduled == Date(epoch: now + 1200))
        #expect(detail.stops[2].predicted == Date(epoch: now + 1380))
    }

    @Test func withoutAVehicleTheClockPlacesTheTrain() async throws {
        let body = try JSONSerialization.data(withJSONObject: ["status": "OK", "code": 200, "text": "OK", "data": trip(vehicle: nil)])
        server.handler = { _ in HTTPResult(status: 200, data: body) }
        let detail = try #require(await repository().detail(train))
        // Between two stops: past the first, on its way to the second.
        #expect(detail.stops.map(\.state) == [.current, .upcoming, .upcoming])
        #expect(detail.currentStopName == "Dunakeszi")
        #expect(detail.approachesStop)
    }

    @Test func listDetailsAreKeptAndAFailureIsAskedAgain() async throws {
        server.handler = { _ in .json("{}", status: 503) }
        let trains = repository()
        #expect(await trains.info(train) == nil)
        let body = try JSONSerialization.data(withJSONObject: ["status": "OK", "code": 200, "text": "OK", "data": trip(vehicle: nil)])
        server.handler = { _ in HTTPResult(status: 200, data: body) }
        let info = try #require(await trains.info(train))
        #expect(info.originName == "Budapest-Nyugati")
        #expect(info.stopNames == ["Budapest-Nyugati", "Dunakeszi", "Vác"])
        _ = await trains.info(train)
        #expect(server.requests.count == 2)
        #expect(server.requests.last?.path.contains("date=20261225") == true)
    }

    // MARK: Stations

    @Test func aPlaceNamesItsStationNotTheBusStop() async {
        server.handler = { _ in Self.ok(["entry": ["stopIds": ["BKK_H", "BKK_S2", "BKK_S3"]], "references": Self.references]) }
        let trains = repository()
        #expect(await trains.station("vác") == TrainStation(stopId: "BKK_S3", name: "Vác"))
        #expect(await trains.station("VAC")?.stopId == "BKK_S3") // remembered under the same key
        #expect(server.requests.count == 1)
        #expect(await trains.station("vá") == nil)
        #expect(await trains.station("szeged") == nil)
    }

    @Test func stationCallsLeaveOutTheCancelledAndMarkTheGone() async {
        let now = now
        server.handler = { _ in
            Self.ok(["entry": ["stopTimes": [
                ["tripId": "gone", "stopId": "BKK_S2", "departureTime": now - 600],
                ["tripId": "late", "stopId": "BKK_S2", "departureTime": now - 60, "predictedDepartureTime": now + 240],
                ["tripId": "cancelled", "stopId": "BKK_S2", "departureTime": now + 300, "canceled": true],
            ]]])
        }
        let calls = await repository().calls(at: TrainStation(stopId: "BKK_S2", name: "Dunakeszi"))
        #expect(Set(calls.keys) == ["gone", "late"])
        #expect(calls["gone"]?.passed == true)
        #expect(calls["late"]?.passed == false)
        #expect(calls["late"]?.delaySeconds == 300)
        #expect(calls["gone"]?.delaySeconds == nil)
    }
}

/// The second source: only ever adds, never fails loudly.
@Suite struct ExtendedRailRepositoryTests {
    private let server = FakeServer()
    private let store = MemoryStore()

    private func repository(_ url: String? = "https://rail.test/graphql", clock: @escaping @Sendable () -> Int = { Date().epochMs }) -> ExtendedRailRepository {
        ExtendedRailRepository(client: ExtendedRailClient(transport: server, url: url), store: store, nowMs: clock)
    }

    private static func live(_ number: String, id: String, uic: String) -> [String: Any] {
        ["vehicleId": "v\(number)", "lat": 47.0, "lon": 19.0, "lastUpdated": Date().epochSeconds, "uicCode": uic,
         "trip": ["gtfsId": id, "tripShortName": "\(number) InterCity", "tripHeadsign": "Szeged", "serviceDate": "2026-12-25", "route": ["longName": "IC"]]]
    }

    private static func query(_ request: FakeServer.Request) -> String { request.fields["query"] as? String ?? "" }

    private static var services: [String: Any] { ["infoServices": [["name": "Klíma"], ["name": "Étkezőkocsi", "fromStopIndex": 0, "tillStopIndex": 1]]] }

    @Test func offMeansNoRequestAndNoAnswer() async {
        let rail = repository(nil)
        #expect(await rail.activeTrains(now: Date()) == nil)
        #expect(await rail.services(for: ["702"]).isEmpty)
        #expect(server.requests.isEmpty)
        #expect(await !rail.isEnabled)
        await rail.client.update("http://rail.test") // only https
        #expect(await !rail.isEnabled)
    }

    @Test func liveTrainsAreSharedForHalfAMinuteAndBrokenOnesSkipped() async {
        server.handler = { _ in
            .json(["data": ["vehiclePositions": [Self.live("702", id: "1:7", uic: "915504311738"), Self.live("702", id: "1:7", uic: "915504311738"), ["lat": "broken"]]]])
        }
        let time = Moment()
        let rail = repository(clock: { time.ms })
        async let first = rail.activeTrains(now: Date()), second = rail.activeTrains(now: Date())
        let (a, b) = await (first, second)
        #expect(a?.map(\.id) == ["x2:1:7@20261225"])
        #expect(a == b)
        #expect(a?.first?.trainNumber == "702")
        #expect(server.requests.count == 1)
        time.ms += 31_000
        _ = await rail.activeTrains(now: Date())
        #expect(server.requests.count == 2)
    }

    @Test func servicesComeInOneRequestAndStayOverARestart() async {
        server.handler = { request in
            Self.query(request).contains("vehiclePositions(")
                ? .json(["data": ["vehiclePositions": [Self.live("702", id: "1:7", uic: "1"), Self.live("704", id: "1:8", uic: "2")]]])
                : .json(["data": ["t0": Self.services, "t1": ["infoServices": [[String: Any]]()]]])
        }
        let found = await repository().services(for: ["702", "704", "999", "702"])
        #expect(found["702"]?.map(\.name) == ["Klíma", "Étkezőkocsi"])
        #expect(found["704"] == [])
        #expect(found["999"] == nil)
        #expect(server.requests.count == 2)
        #expect(Self.query(server.requests[1]).contains(#"trip(id: "1:7", serviceDay: "20261225")"#))
        // The next start reads them back without asking.
        #expect(await repository().services(for: ["702"])["702"]?.count == 2)
        #expect(server.requests.count == 2)
    }

    @Test func aTrainNotRunningIsNotAskedForAgainRightAway() async {
        server.handler = { _ in .json(["data": ["vehiclePositions": [[String: Any]]()]]) }
        let time = Moment()
        let rail = repository(clock: { time.ms })
        _ = await rail.services(for: ["702"])
        time.ms += 60_000
        _ = await rail.services(for: ["702"])
        #expect(server.requests.count == 1)
        time.ms += 5 * 60_000
        _ = await rail.services(for: ["702"])
        #expect(server.requests.count == 2)
    }

    /// FUTÁR's 27423 is this source's 2742 when both name the same vehicle.
    @Test func theVehicleDecidesTheNumber() async {
        server.handler = { _ in .json(["data": ["vehiclePositions": [Self.live("2742", id: "1:7", uic: "915504311738"), Self.live("310", id: "1:9", uic: "7")]]]) }
        func train(_ trip: String, _ vehicle: String) -> ActiveTrain {
            ActiveTrain(vehicle: TrackedVehicle(vehicleId: vehicle, tripId: trip, routeId: "BKK_IC", lat: 47, lon: 19))
        }
        let numbers = await repository().sourceNumbers([train("BKK_27423_39", "BKK_915504311738"), train("BKK_3105_1", "BKK_5")])
        #expect(numbers == ["27423": "2742", "3105": "3105"])
    }

    @Test func aLimitPausesTheSource() async {
        server.handler = { _ in .json("{}", status: 429) }
        let rail = repository()
        #expect(await rail.activeTrains(now: Date()) == nil)
        #expect(await rail.activeTrains(now: Date()) == nil)
        #expect(server.requests.count == 1)
    }

    /// A ride gives up on a train that is gone, but waits for the network.
    @Test func aBrokenConnectionIsNotAMissingTrain() async {
        let rail = repository(), id = SecondaryTripId.make("1:7", serviceDate: "20261225")
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await rail.journey(id, previous: nil) }
        server.handler = { _ in .json("{}", status: 502) }
        await #expect(throws: APIError.http(502)) { try await rail.journey(id, previous: nil) }
        server.handler = { _ in .json(["data": ["trip": NSNull()]]) }
        await #expect(throws: APIError.rejected("A vonat adatai most nem érhetők el.")) { try await rail.journey(id, previous: nil) }
    }

    @Test func coachServicesFollowTheRouteAndTheDay() async {
        let departure = ExtendedRailRepository.Departure(tripId: "BKK_x", trip: .coach(routeShortName: "722", sourceBase: "hkir:hkir_722_5"), serviceDate: "20261225")
        server.handler = { request in
            let query = Self.query(request)
            if query.contains("routes(name:") {
                return .json(["data": ["r0": [
                    ["shortName": "722", "mode": "COACH", "trips": [["gtfsId": "hkir:hkir_722_5-1"], ["gtfsId": "hkir:hkir_722_59-1"]]],
                    ["shortName": "7220", "mode": "COACH", "trips": [["gtfsId": "hkir:hkir_722_5-9"]]],
                ]]])
            }
            return .json(["data": ["t0": Self.services]])
        }
        let rail = repository()
        #expect(await rail.services(for: [departure])["BKK_x"]?.count == 2)
        #expect(!server.requests.contains { Self.query($0).contains("_5-9") })
        _ = await rail.services(for: [departure])
        #expect(server.requests.count == 2)
    }

    private final class Moment: @unchecked Sendable {
        var ms = Date().epochMs
    }
}
