import Foundation
import Testing
@testable import VeszBuszCore

/// Departures and stops, from FUTÁR's answers to what a screen shows.
@Suite struct StopRepositoryTests {
    private let server = FakeServer()
    private let store = MemoryStore()

    private struct NoTokens: TokenProvider { func idToken(forceRefresh: Bool) async throws -> String? { nil } }

    private func repository(patience: Duration = .seconds(3)) throws -> StopRepository {
        StopRepository(
            futar: FutarClient(config: testConfig, transport: server),
            backend: BackendClient(config: testConfig, transport: server, tokens: NoTokens()),
            database: try Database(path: nil), store: store, patience: patience
        )
    }

    private static func call(_ trip: String, in minutes: Double, late: Double? = nil, _ more: [String: Any] = [:]) -> [String: Any] {
        let planned = Date().epochSeconds + Int(minutes * 60)
        var call: [String: Any] = ["tripId": trip, "stopId": "BKK_F1", "arrivalTime": planned, "departureTime": planned, "stopHeadsign": "Kelenföld"]
        if let late { call["predictedArrivalTime"] = planned + Int(late * 60) }
        return call.merging(more) { $1 }
    }

    private static func answer(_ calls: [[String: Any]], alerts: [String: Any] = [:], ways: [String: String] = [:]) -> HTTPResult {
        let trips = Dictionary(calls.map { call in
            let id = call["tripId"] as! String
            var trip: [String: Any] = ["id": id, "routeId": "BKK_R"]
            trip["directionId"] = ways[id]
            return (id, trip)
        }) { $1 }
        return .json(["status": "OK", "code": 200, "text": "OK", "data": [
            "entry": ["stopTimes": calls],
            "references": [
                "trips": trips, "alerts": alerts,
                "routes": ["BKK_R": ["id": "BKK_R", "shortName": "7E", "color": "009EE3", "textColor": "FFFFFF", "type": "BUS"]],
                "stops": ["BKK_F1": ["id": "BKK_F1", "name": "Blaha Lujza tér M", "lat": 47.5, "lon": 19.07, "routeIds": ["BKK_R"]]],
            ],
        ]])
    }

    @Test func departuresCarryDelayAndLeaveOutTheCancelled() async throws {
        server.handler = { _ in
            Self.answer([
                Self.call("late", in: 9, late: 4), Self.call("soon", in: 5, late: 0),
                Self.call("cancelled", in: 2, late: 0, ["canceled": true]), Self.call("planned", in: 20),
            ])
        }
        let board = try await repository().board("BKK_F1")
        #expect(board.arrivals.map(\.tripId) == ["soon", "late", "planned"])
        #expect(board.arrivals.map(\.delayMinutes) == [0, 4, nil])
        #expect(board.arrivals.map(\.status) == [.onTime, .slightDelay, .unknown])
        #expect(board.arrivals[0].routeShortName == "7E")
        #expect(board.arrivals[0].routeColor == "#009EE3")
        #expect(board.stop?.name == "Blaha Lujza tér M")
        #expect(!board.isTimetable)
    }

    @Test func whereALineEndsTheStopsNextToItAreOffered() async throws {
        func stop(_ id: String, _ lat: Double, lines: [String] = ["7"]) -> TransitStop {
            TransitStop(id: id, name: id, lat: lat, lon: 19.07, routeIds: lines, routeShortNames: lines)
        }
        let stops = try repository(), end = stop("BKK_END", 47.5)
        try await stops.database.save(stops: [
            end, stop("BKK_NEXT", 47.5005), stop("BKK_NEAR", 47.5015), stop("BKK_FAR", 47.51), stop("AREA_1", 47.5001), stop("BKK_NOTHING", 47.5002, lines: []),
        ])
        #expect(await stops.neighbours(of: end).map(\.id) == ["BKK_NEXT", "BKK_NEAR"])
        #expect(server.requests.isEmpty)
    }

    @Test func theStationUnderABusStopIsFoundByItsName() async throws {
        func stop(_ id: String, _ name: String, _ lat: Double, _ lines: [String]) -> TransitStop {
            TransitStop(id: id, name: name, lat: lat, lon: 19.05, routeIds: lines, routeShortNames: lines)
        }
        let stops = try repository(), bus = stop("BKK_BUS", "Nyugati pályaudvar M (Podmaniczky utca)", 47.51, ["72"])
        let alone = stop("BKK_ALONE", "Báthory utca", 47.5095, ["72"])
        try await stops.database.save(stops: [
            bus, alone, stop("BKK_M3A", "Nyugati pályaudvar", 47.511, ["M3"]), stop("BKK_M3B", "Nyugati pályaudvar", 47.5111, ["M3"]),
            stop("BKK_INSTEAD", "Nyugati pályaudvar M", 47.5105, ["9", "M2", "909"]),
            stop("BKK_M2", "Kossuth Lajos tér", 47.5101, ["M2"]), stop("BKK_AWAY", "Nyugati pályaudvar", 47.53, ["M1"]),
        ])
        let found = await stops.railLines(at: [bus, alone])
        #expect(found["BKK_BUS"] == [TransferLine(shortName: "M3", color: "#0066B3", rank: 0)])
        #expect(found["BKK_ALONE"] == [])
    }

    @Test func theChristmasTramGoesTheSameWay() {
        #expect(rankedHeadings(["Széll Kálmán tér M", "Széll Kálmán tér M ❆", "Örs vezér tere M+H"]) == ["Széll Kálmán tér M", "Örs vezér tere M+H"])
    }

    /// Both platforms of tram 4-6 carry the same lines; only the departures tell which way each goes.
    @Test func theTwoSidesOfARoadAreToldApart() async throws {
        @Sendable func call(_ stop: String, _ headsign: String, _ more: [String: Any] = [:]) -> [String: Any] {
            Self.call("t", in: 5, ["stopId": stop, "stopHeadsign": headsign].merging(more) { $1 })
        }
        server.handler = { _ in
            Self.answer([
                call("BKK_F1", "Széll Kálmán tér M"), call("BKK_F2", "Újbuda-központ M"), call("BKK_F1", "Blaha Lujza tér M"),
                call("BKK_F2", "Etele tér ► Móricz Zsigmond körtér M"), call("BKK_F2", "Móricz Zsigmond körtér M"),
                call("BKK_F1", "Nem jön", ["canceled": true]), call("BKK_F9", "Nem kérdeztük"),
            ])
        }
        let stops = ["BKK_F1", "BKK_F2", "BKK_F3", "hkir_1"].map { TransitStop(id: $0, name: "Blaha Lujza tér M", lat: 47.5, lon: 19.07) }
        let repository = try repository()
        let headings = try await repository.headings(stops)
        #expect(headings == ["BKK_F1": ["Széll Kálmán tér M"], "BKK_F2": ["Móricz Zsigmond körtér M", "Újbuda-központ M"]])
        #expect(headingText(headings["BKK_F2"]) == "Móricz Zsigmond körtér\u{A0}M · Újbuda-központ\u{A0}M\u{A0}felé")
        #expect(headingText(headings["BKK_F3"]) == nil)
        #expect(repository.savedHeadings == headings)
        // One question for all of them, and none about the regional stop.
        #expect(server.requests.count == 1)
        #expect(server.requests[0].path.contains("stopId=BKK_F1&stopId=BKK_F2&stopId=BKK_F3&"))
        // FUTÁR answers with an error above 200.
        #expect(server.requests[0].path.contains("limit=200&"))
        #expect(try await repository.headings([stops[3]]).isEmpty)
        #expect(server.requests.count == 1)
    }

    /// Busy stops can fill the whole answer, and the quiet ones beside them then seem to go nowhere.
    @Test func aFullAnswerIsAskedAgainInHalves() async throws {
        server.handler = { request in
            let calls = (0..<200).map { Self.call("t\($0)", in: 5, ["stopId": "BKK_F1", "stopHeadsign": "Széll Kálmán tér M"]) }
            if request.path.contains("stopId=BKK_F1&stopId=BKK_F2") { return Self.answer(calls) }
            return Self.answer([Self.call("q", in: 5, [
                "stopId": request.path.contains("BKK_F2") ? "BKK_F2" : "BKK_F1", "stopHeadsign": "Újbuda-központ M",
            ])])
        }
        let stops = ["BKK_F1", "BKK_F2"].map { TransitStop(id: $0, name: "Blaha Lujza tér M", lat: 47.5, lon: 19.07) }
        #expect(try await repository().headings(stops).keys.sorted() == ["BKK_F1", "BKK_F2"])
        #expect(server.requests.count == 3)
    }

    @Test func departuresOnScreenTellTheDirectionToo() throws {
        let repository = try repository(), now = Date()
        func leaving(_ headsign: String) -> StopArrival {
            StopArrival(tripId: headsign, routeShortName: "4", routeColor: "FFD800", headsign: headsign, live: now.addingTimeInterval(300))
        }
        let stop = TransitStop(id: "BKK_F1", name: "Blaha Lujza tér M", lat: 47.5, lon: 19.07)
        var board = DepartureBoard(
            stop: stop, arrivals: ["Blaha Lujza tér M", "Újbuda-központ M", "Széll Kálmán tér M ❆", "Széll Kálmán tér M"].map(leaving), refreshAfterMs: 30_000, loadedAt: now
        )
        #expect(repository.headings("BKK_F1", from: board) == ["Széll Kálmán tér M", "Újbuda-központ M"])
        #expect(repository.savedHeadings["BKK_F1"] == ["Széll Kálmán tér M", "Újbuda-központ M"])
        // Outside Budapest the names tell little, and an empty board nothing: what is known stays.
        #expect(repository.headings("hkir_1", from: board) == nil)
        board.arrivals = []
        #expect(repository.headings("BKK_F1", from: board) == nil)
        #expect(repository.savedHeadings["BKK_F1"]?.count == 2)
        #expect(server.requests.isEmpty)
    }

    @Test func aStopTellsItsLinesByDirection() async throws {
        @Sendable func direction(_ id: String, _ headsigns: [String]) -> [String: Any] {
            ["directionId": id, "groups": [String: Any](), "stopTimes": headsigns.map { ["stopHeadsign": $0, "arrivalTime": 1, "departureTime": 1] as [String: Any] }]
        }
        @Sendable func route(_ id: String, _ name: String) -> [String: Any] { ["id": id, "shortName": name, "type": "BUS"] }
        server.handler = { _ in
            .json(["status": "OK", "code": 200, "text": "OK", "data": [
                "entry": ["stopId": "BKK_F1", "schedules": [
                    ["routeId": "BKK_107", "directions": [direction("0", ["Infopark ► BudaPart"])]],
                    ["routeId": "BKK_7E", "directions": [
                        direction("0", ["Bosnyák tér", "Újpalota, Nyírpalota út ❄", "Újpalota, Nyírpalota út"]), direction("1", ["Blaha Lujza tér M"]),
                    ]],
                    // The bus that stands in for the tram, and goes where one of its directions does.
                    ["routeId": "BKK_VP06", "directions": [direction("0", ["Széll Kálmán tér M"])]],
                    ["routeId": "BKK_6", "directions": [direction("0", ["Móricz Zsigmond körtér M"]), direction("1", ["Széll Kálmán tér M"])]],
                ]],
                "references": [
                    "routes": ["BKK_107": route("BKK_107", "107"), "BKK_7E": route("BKK_7E", "7E"), "BKK_VP06": route("BKK_VP06", "6"), "BKK_6": route("BKK_6", "6")],
                    "stops": ["BKK_F1": ["id": "BKK_F1", "name": "Blaha Lujza tér M", "lat": 47.5, "lon": 19.07]],
                ],
            ]])
        }
        let lines = try await repository().lines("BKK_F1")
        #expect(lines.map { "\($0.name) \($0.heading)" } == ["6 Móricz Zsigmond körtér M", "6 Széll Kálmán tér M", "7E Újpalota, Nyírpalota út", "107 BudaPart"])
        #expect(lines[1].routeId == "BKK_6")
        #expect(lines[2] == StopLine(routeId: "BKK_7E", name: "7E", way: "0", heading: "Újpalota, Nyírpalota út"))
        #expect(server.requests.count == 1)
    }

    @Test func withoutATimetableTheDeparturesTellTheLines() async throws {
        server.handler = { request in
            guard request.path.contains("arrivals-and-departures") else { return .json(["status": "ERROR", "code": 500, "text": "ERROR"]) }
            return Self.answer([Self.call("a", in: 5), Self.call("b", in: 9, ["stopHeadsign": "Gazdagréti tér"]), Self.call("c", in: 12)], ways: ["a": "0", "b": "0", "c": "0"])
        }
        #expect(try await repository().lines("BKK_F1") == [StopLine(routeId: "BKK_R", name: "7E", way: "0", heading: "Kelenföld")])
    }

    @Test func onlyTheChosenDirectionIsKept() async throws {
        server.handler = { _ in
            Self.answer([
                Self.call("there", in: 5), Self.call("back", in: 6, ["stopHeadsign": "Újpalota"]), Self.call("short", in: 7, ["stopHeadsign": "Astoria M"]),
            ], ways: ["there": "1", "back": "0", "short": "1"])
        }
        let arrivals = try await repository().board("BKK_F1").arrivals
        let there = StopLine(routeId: "BKK_R", name: "7E", way: "1", heading: "Kelenföld")
        #expect(arrivals.only([there]).map(\.tripId) == ["there", "short"])
        #expect(arrivals.only([]).count == 3)
        #expect(arrivals.only([StopLine(routeId: "BKK_X", name: "8E", way: "1", heading: "Gazdagrét")]).isEmpty)
        // A replacement bus, whose directions are numbered the other way round.
        #expect(arrivals.only([StopLine(routeId: "BKK_VP7", name: "7E", way: "0", heading: "Újpalota")]).map(\.tripId) == ["back"])
    }

    /// There the name and the terminus are all there is to go by.
    @Test func linesOutsideBudapestAreToldApartToo() {
        let arrivals = [("5", "Hegy utca"), ("6", "Hegy utca"), ("5", "Vasútállomás"), ("5", "Hegy utca")].enumerated().map { index, line in
            StopArrival(tripId: "\(index)", routeShortName: line.0, routeColor: "", headsign: line.1, live: Date().addingTimeInterval(Double(index) * 60 + 300))
        }
        let lines = arrivals.lines(at: "Vasútállomás")
        #expect(lines.map { "\($0.name) \($0.heading)" } == ["5 Hegy utca", "6 Hegy utca"])
        #expect(arrivals.only([lines[0]]).map(\.tripId) == ["0", "3"])
    }

    @Test func theMostFrequentDirectionsComeFirst() {
        #expect(rankedHeadings(["B", "A", "C", "A", "D", "C"]) == ["A", "C", "B"])
        #expect(rankedHeadings([]).isEmpty)
    }

    /// At a terminus only the departure is predicted, and the arrival is minutes earlier.
    @Test func aPredictedDepartureIsComparedWithTheDeparture() async throws {
        let start = Date().epochSeconds + 600
        server.handler = { _ in
            Self.answer([["tripId": "t", "stopId": "BKK_F1", "arrivalTime": start - 300, "departureTime": start, "predictedDepartureTime": start + 60]])
        }
        let arrival = try #require(try await repository().board("BKK_F1").arrivals.first)
        #expect(arrival.delayMinutes == 1)
        #expect(arrival.scheduledArrival == Date(epoch: start))
    }

    @Test func aBusThatHasToBeAskedForSaysSo() async throws {
        server.handler = { _ in Self.answer([Self.call("a", in: 5, ["mayRequireBooking": true]), Self.call("b", in: 9)]) }
        #expect(try await repository().board("BKK_F1").arrivals.map(\.onRequest) == [true, nil])
    }

    @Test func theSnowflakeAfterADestinationIsAMarkAndNoPartOfTheName() async throws {
        server.handler = { _ in
            Self.answer([Self.call("a", in: 5, ["stopHeadsign": "Újbuda-központ M \u{2744}"]), Self.call("b", in: 9, ["stopHeadsign": "Újbuda-központ M"])])
        }
        let arrivals = try await repository().board("BKK_F1").arrivals
        #expect(arrivals.map(\.headsign) == ["Újbuda-központ M", "Újbuda-központ M"])
        #expect(arrivals.map(\.airConditioned) == [true, nil])
        #expect("Krisztina körút ► Újbuda-központ M \u{2744}\u{FE0F}".headsignEnd == "Újbuda-központ M")
        #expect("Széll Kálmán tér M \u{2746}".headsignEnd == "Széll Kálmán tér M")
    }

    @Test func onlyAlertsOfThisStopOrOfNoneAreShownAndOldOrEndedOnesAreNot() async throws {
        let now = Date().epochSeconds
        func alert(_ id: String, stops: [String], start: Int, end: Int? = nil) -> [String: Any] {
            var alert: [String: Any] = ["id": id, "stopIds": stops, "start": start, "header": ["translations": ["hu": "terelés"]]]
            alert["end"] = end
            return alert
        }
        let alerts = [
            "here": alert("here", stops: ["BKK_F1"], start: now - 3600), "line": alert("line", stops: [], start: now - 3600, end: now + 3600),
            "ended": alert("ended", stops: [], start: now - 3600, end: now - 60),
            "elsewhere": alert("elsewhere", stops: ["BKK_F9"], start: now - 3600), "old": alert("old", stops: [], start: now - 8 * 86_400),
        ]
        let answer = Self.answer([Self.call("t", in: 5)], alerts: alerts)
        server.handler = { _ in answer }
        #expect(Set(try await repository().board("BKK_F1").alerts.map(\.id)) == ["here", "line"])
    }

    /// The 16 calls at two sides of the same square and ends at the second: no departure for those who wait there.
    @Test func whatEndsAtThisStopIsNoDeparture() async throws {
        let here = "Blaha Lujza tér M"
        server.handler = { _ in
            Self.answer([
                Self.call("ends", in: 2, ["stopHeadsign": here, "stopSequence": 9]),
                Self.call("ends-with-via", in: 3, ["stopHeadsign": "Budai Vár ► \(here)", "stopSequence": 9]),
                Self.call("round-trip", in: 4, ["stopHeadsign": here, "stopSequence": 0]),
                // FUTÁR counts from 1, and nothing arrives at the first stop.
                Self.call("round-trip-from-1", in: 4.5, ["stopHeadsign": here, "stopSequence": 1, "arrivalTime": NSNull()]),
                Self.call("goes-on", in: 5, ["stopHeadsign": "Blaha Lujza tér", "stopSequence": 9]),
            ])
        }
        let stops = try repository()
        let arrivals = try await stops.board("BKK_F1").arrivals
        #expect(arrivals.map(\.tripId) == ["round-trip", "round-trip-from-1", "goes-on"])
        #expect(arrivals.allSatisfy { $0.stopId == "BKK_F1" })
        // Whoever sits on it is still found by it.
        #expect(try await stops.recentDepartures("BKK_F1", minutesBefore: 5, minutesAfter: 10).count == 5)
    }

    /// Some lines only let people off on their way into the city.
    @Test func whereNobodyMayGetOnIsNoDeparture() async throws {
        server.handler = { _ in Self.answer([Self.call("off-only", in: 2, ["pickupAllowed": false]), Self.call("both", in: 3, ["pickupAllowed": true])]) }
        #expect(try await repository().board("BKK_F1").arrivals.map(\.tripId) == ["both"])
    }

    /// One that stands here for a while is still to be caught after it has arrived.
    @Test func theBoardTellsWhenItLeavesNotWhenItArrives() async throws {
        let leaves = Date().epochSeconds + 600
        @Sendable func call(_ trip: String, _ more: [String: Any]) -> [String: Any] {
            Self.call(trip, in: 0, ["arrivalTime": leaves - 180, "departureTime": leaves].merging(more) { $1 })
        }
        server.handler = { _ in
            Self.answer([
                call("planned", [:]), call("both", ["predictedArrivalTime": leaves - 100, "predictedDepartureTime": leaves + 60]),
                // Late, but there is time to make up for it.
                call("waits", ["predictedArrivalTime": leaves - 100]), call("late", ["predictedArrivalTime": leaves + 120]),
                // It does not stand here: early is early.
                call("early", ["arrivalTime": leaves, "predictedArrivalTime": leaves - 60]),
            ])
        }
        let arrivals = Dictionary(uniqueKeysWithValues: try await repository().board("BKK_F1").arrivals.map { ($0.tripId, $0) })
        #expect(arrivals.mapValues { $0.effectiveArrival.epochSeconds - leaves } == ["planned": 0, "both": 60, "waits": 0, "late": 120, "early": -60])
        #expect(arrivals.compactMapValues(\.delayMinutes) == ["both": 1, "waits": 0, "late": 2, "early": -1])
    }

    @Test func aSearchThatIsTurnedAwayIsNotAnEmptyOne() async throws {
        server.handler = { _ in .json(["status": "ERROR", "code": 429, "text": "LIMIT_EXCEEDED"]) }
        await #expect(throws: APIError.self) { try await self.repository().search("Blaha") }
    }

    /// Works in two parts, the first of them over.
    @Test func newsWithSeveralDatesLastUntilTheLast() async throws {
        let now = Date().epochSeconds
        let works: [String: Any] = ["id": "works", "header": ["translations": ["hu": "Terelés"]], "activeWindows": [
            ["from": now - 90_000, "to": now - 80_000], ["from": now - 600, "to": now + 600],
        ]]
        let answer = Self.answer([Self.call("t", in: 5)], alerts: ["works": works])
        server.handler = { _ in answer }
        #expect(try await repository().board("BKK_F1").alerts.map(\.id) == ["works"])
    }

    @Test func whoFailsAgainAndAgainAsksLessOften() {
        #expect((1...6).map { URLError(.timedOut).retrySeconds(after: $0) } == [5, 10, 20, 60, 60, 60])
        #expect(APIError.http(429).retrySeconds(after: 1) == 60)
    }

    @Test func aSlowAnswerIsNotWaitedFor() async {
        #expect(await within(seconds: 5) { 1 } == 1)
        let start = Date()
        #expect(await within(seconds: 0.05) { try? await Task.sleep(for: .seconds(2)); return 1 } == nil)
        #expect(Date().timeIntervalSince(start) < 1.5)
    }

    @Test func aBrokenLiftElsewhereIsNoNewsHereAndTheNewestComesFirst() async throws {
        func alert(_ id: String, _ title: String, _ start: Int, stops: [String] = []) -> [String: Any] {
            ["id": id, "header": ["translations": ["hu": title]], "start": Date().epochSeconds - start, "stopIds": stops]
        }
        let alerts = [
            "far": alert("far", "Pillangó utca állomás akadálymentesen nem érhető el", 60),
            "here": alert("here", "Blaha Lujza tér állomás akadálymentesen nem érhető el", 600),
            "old": alert("old", "Terelés", 9_000), "new": alert("new", "Ritkábban jár", 300),
            // The square's own answer names the platform.
            "platform": alert("platform", "Áthelyezett megálló", 7_000, stops: ["BKK_F1"]),
        ]
        let answer = Self.answer([Self.call("t", in: 5, ["alertIds": ["far", "old"]])], alerts: alerts)
        server.handler = { _ in answer }
        for id in ["BKK_F1", "BKK_CS1"] {
            let stops = try repository()
            try await stops.database.save(stops: [TransitStop(id: id, name: "Blaha Lujza tér M", lat: 47.5, lon: 19.07)])
            let board = try await stops.board(id)
            #expect(board.alerts.map(\.id) == ["new", "here", "platform", "old"])
            #expect(board.arrivals.map(\.alertIds) == [["old"]])
        }
    }

    @Test func anEmptyHourIsFollowedByWhatLeavesLater() async throws {
        server.handler = { request in
            Self.answer(request.path.contains("minutesAfter=360") ? [Self.call("first", in: 200), Self.call("second", in: 215)] : [])
        }
        let stops = try repository()
        let board = try await stops.board("BKK_F1")
        #expect(board.arrivals.isEmpty)
        #expect(board.upcoming(Date()).map(\.tripId) == ["first", "second"])
        _ = try await stops.board("BKK_F1", force: true)
        #expect(server.requests.count { $0.path.contains("minutesAfter=360") } == 1) // the far look is kept for a while
        #expect(await stops.cachedBoard("BKK_F1")?.later?.count == 2)
    }

    @Test func aFailedLookAheadLeavesTheEmptyBoardStanding() async throws {
        server.handler = { request in
            if request.path.contains("minutesAfter=360") { throw URLError(.timedOut) }
            return Self.answer([])
        }
        let board = try await repository().board("BKK_F1")
        #expect(board.later == nil)
        #expect(board.upcoming(Date()).isEmpty)
    }

    /// The slow second look goes on, and is there for the next round.
    @Test func aSlowLookAheadDoesNotHoldBackTheEmptyHour() async throws {
        server.handler = { request in
            guard request.path.contains("minutesAfter=360") else { return Self.answer([]) }
            try await Task.sleep(for: .milliseconds(400))
            return Self.answer([Self.call("first", in: 200)])
        }
        let stops = try repository(patience: .milliseconds(20))
        #expect(try await stops.board("BKK_F1").later == nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(try await stops.board("BKK_F1").later?.map(\.tripId) == ["first"])
    }

    /// Many screens may ask at once.
    @Test func screensAskingTogetherShareOneRequest() async throws {
        server.handler = { _ in
            try await Task.sleep(for: .milliseconds(30))
            return Self.answer([Self.call("t", in: 5)])
        }
        let stops = try repository()
        async let a = stops.board("BKK_F1"), b = stops.board("BKK_F1"), c = stops.board("BKK_F1")
        #expect(try await [a, b, c].allSatisfy { $0.arrivals.count == 1 })
        #expect(server.requests.count == 1)
    }

    @Test func aRefusalIsAnErrorNotAnEmptyBoard() async throws {
        server.handler = { _ in .json(#"{"status":"LIMIT_EXCEEDED","code":400,"text":"API limit exceeded."}"#) }
        await #expect(throws: APIError.self) { try await repository().board("BKK_F1") }
        server.handler = { _ in .json("", status: 429) }
        await #expect(throws: APIError.http(429)) { try await repository().board("BKK_F1") }
    }

    // MARK: Stops

    @Test func nearbyStopsAreSortedAndKeptForOfflineUse() async throws {
        server.handler = { _ in
            .json(["status": "OK", "code": 200, "text": "OK", "data": ["list": [
                ["id": "BKK_far", "name": "Távoli", "lat": 47.502, "lon": 19.0], ["id": "BKK_near", "name": "Közeli", "lat": 47.5005, "lon": 19.0],
            ]]])
        }
        let stops = try repository(), here = GeoPt(lat: 47.5, lon: 19.0)
        #expect(try await stops.nearby(here, radius: 350).map(\.id) == ["BKK_near", "BKK_far"])
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        #expect(try await stops.nearby(here, radius: 350).map(\.id) == ["BKK_near", "BKK_far"])
        #expect(try await stops.search("közel").map(\.id) == ["BKK_near"])
    }

    @Test func theNearestStopsWithLinesStandInForFavourites() async throws {
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        let stops = try repository(), here = GeoPt(lat: 47.5, lon: 19.0)
        func stop(_ id: String, _ steps: Double, lines: [String] = ["7"], code: String? = nil) -> TransitStop {
            var stop = makeStop(id, 47.5 + steps * 0.0005, name: id)
            stop.routeShortNames = lines
            stop.code = code
            return stop
        }
        try await stops.database.save(stops: [
            stop("BKK_4", 5), stop("BKK_1", 1), stop("BKK_entrance", 0, code: "CS011732"), stop("BKK_closed", 0.5, lines: []),
            stop("BKK_2", 2), stop("BKK_3", 3), stop("BKK_far", 40),
        ])
        #expect(await stops.around(here).map(\.id) == ["BKK_1", "BKK_2", "BKK_3", "BKK_4"])
        #expect(await stops.around(GeoPt(lat: 46, lon: 18)).isEmpty)
    }

    private func withStopList(patience: Duration = .seconds(3)) async throws -> StopRepository {
        let stops = try repository(patience: patience)
        try await stops.database.save(stops: (0..<1_100).map { makeStop("BKK_\($0)", 47.5 + Double($0) * 0.001, name: "Megálló \($0)") })
        return stops
    }

    /// Standing in a stop with a connection that hangs: the phone knows it anyway.
    @Test func aHangingConnectionDoesNotHoldBackTheStopsOnThePhone() async throws {
        server.handler = { _ in
            try await Task.sleep(for: .seconds(5))
            throw URLError(.timedOut)
        }
        let stops = try await withStopList(patience: .milliseconds(20)), start = ContinuousClock.now
        #expect(try await stops.nearby(GeoPt(lat: 47.5, lon: 19), radius: 50).map(\.id) == ["BKK_0"])
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func notKnowingIsNotTheSameAsNoStopNearby() async throws {
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        let here = GeoPt(lat: 46, lon: 18)
        await #expect(throws: URLError.self) { try await repository().nearby(here, radius: 350) }
        #expect(try await withStopList().nearby(here, radius: 350).isEmpty)
    }

    /// Before the list is downloaded, one stop seen earlier must not hide the others.
    @Test func searchAsksFutarWhileTheListIsMissing() async throws {
        let stops = try repository()
        try await stops.database.save(stops: [makeStop("BKK_1", 47.5, name: "Astoria M")])
        server.handler = { _ in
            .json(["status": "OK", "code": 200, "text": "OK", "data": [
                "entry": ["stopIds": ["BKK_1", "BKK_2"]],
                "references": ["stops": [
                    "BKK_1": ["id": "BKK_1", "name": "Astoria M", "lat": 47.5, "lon": 19.0], "BKK_2": ["id": "BKK_2", "name": "Astoria M", "lat": 47.5001, "lon": 19.0],
                ]],
            ]])
        }
        #expect(try await stops.search("Astoria").count == 2)
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        #expect(try await stops.search("Astoria").count == 2)

        let complete = try await withStopList(), before = server.requests.count
        #expect(try await complete.search("Megálló 7").isEmpty == false)
        #expect(server.requests.count == before)
    }

    @Test func aFailedRefreshKeepsTheLastDeparturesForLater() async throws {
        let stops = try repository()
        server.handler = { _ in Self.answer([Self.call("t", in: 20)]) }
        _ = try await stops.board("BKK_F1")
        server.handler = { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await stops.board("BKK_F1", force: true) }
        #expect(await stops.cachedBoard("BKK_F1")?.arrivals.map(\.tripId) == ["t"])
        // But it never passes for a fresh answer.
        await #expect(throws: URLError.self) { try await stops.board("BKK_F1") }
    }

    @Test func departuresThatHaveAllLeftSayNothingAboutNow() async throws {
        server.handler = { _ in Self.answer([Self.call("t", in: 5)]) }
        let board = try await repository().board("BKK_F1"), now = Date()
        #expect(!board.isSpent(now))
        #expect(!board.isSpent(now.addingTimeInterval(9 * 60)))
        #expect(board.isSpent(now.addingTimeInterval(40 * 60)))
        var empty = board
        empty.arrivals = []
        #expect(!empty.isSpent(now.addingTimeInterval(40 * 60)))
    }

    @Test func theStopListIsDownloadedOnceInHalfADay() async throws {
        let list = (0..<1_200).map { ["id": "BKK_\($0)", "name": "Megálló \($0)", "lat": 47.5, "lon": 19.0] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: list)
        server.handler = { _ in HTTPResult(status: 200, data: data) }
        let stops = try repository()
        await stops.refreshStops()
        await stops.refreshStops()
        #expect(server.requests.count == 1)
        #expect(try await stops.database.stopCount == 1_200)
        await stops.refreshStops(force: true)
        #expect(server.requests.count == 2)
    }

    @Test func timetableStopsAreNeverLive() async throws {
        server.handler = { _ in
            .json(["stop_name": "Eger, Agria Park", "data_type": "scheduled", "arrivals": [
                ["route_short_name": "7A", "headsign": "Eger, Baktai út", "scheduled_time": "2099-01-01T07:23:00Z", "trip_id": "t", "departure_seconds": 26_580],
            ]])
        }
        let board = try await repository().board("hkir_eger")
        #expect(board.isTimetable)
        #expect(board.arrivals.first?.hasPrediction == false)
        #expect(board.arrivals.first?.departureSeconds == 26_580)
        #expect(server.requests.first?.path.hasPrefix("/transit/arrivals") == true)
    }
}

@Suite struct DatabaseTests {
    @Test func anOlderDatabaseIsBroughtUpToDate() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "veszbusz-\(UUID().uuidString).sqlite").path
        do {
            let old = try Database(path: file)
            _ = try await old.addHistory(TripHistoryRow(type: "BOARDED", stopId: "", stopName: "", timestamp: 1, eventId: "bad"))
            _ = try await old.addHistory(TripHistoryRow(type: "BOARDED", stopId: "S", stopName: "Kör", timestamp: 2, eventId: "good"))
            let raw = try SQLiteConnection(path: file)
            try raw.run("DROP INDEX trip_history_time")
            try raw.run("ALTER TABLE favorite_stops DROP COLUMN edited")
            try raw.run("PRAGMA user_version = 1")
        }
        #expect(try await Database(path: file).boardings().map(\.eventId) == ["good"])
        // Only once.
        #expect(try await Database(path: file).boardings().map(\.eventId) == ["good"])
    }

    /// The server would refuse everything sent along with it.
    @Test func aRowWithoutAStopIsNotSent() async throws {
        let database = try Database(path: nil)
        _ = try await database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "S", stopName: " ", timestamp: 1, eventId: "bad"))
        #expect(try await database.pendingHistoryCount == 0)
        _ = try await database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "S", stopName: "Kör", timestamp: 2, eventId: "good"))
        #expect(try await database.historyForSync(limit: 10).map(\.eventId) == ["good"])
        #expect(try await database.pendingHistoryCount == 1)
    }

    /// Stops outside Budapest come only from the search.
    @Test func aRegionalFavouriteKeepsItsPlaceAndLines() async throws {
        let database = try Database(path: nil)
        var stop = makeStop("hkir_eger", 47.9, 20.37)
        stop.routeShortNames = ["12"]
        try await database.addFavorite(stop)
        let saved = try #require(try await database.favorites().first)
        #expect(saved.lat == 47.9)
        #expect(saved.routeShortNames == ["12"])
    }
}
