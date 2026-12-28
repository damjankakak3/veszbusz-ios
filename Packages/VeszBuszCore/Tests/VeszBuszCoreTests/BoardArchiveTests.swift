import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VeszBuszCore

/// What is on screen before the network answers, or when it does not.
@Suite struct BoardArchiveTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("boards-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func board(age: TimeInterval, leavesIn minutes: [Double], isTimetable: Bool = false) -> DepartureBoard {
        let now = Date()
        var board = DepartureBoard(
            arrivals: minutes.map { StopArrival(tripId: "\($0)", routeShortName: "7E", routeColor: "009EE3", headsign: "Kelenföld", live: now.addingTimeInterval($0 * 60)) },
            isTimetable: isTimetable, refreshAfterMs: 30_000
        )
        board.loadedAt = now.addingTimeInterval(-age)
        return board
    }

    @Test func theNextStartOfTheAppKnowsTheLastDepartures() async throws {
        let folder = try Self.folder()
        let saved = Self.board(age: 60, leavesIn: [3, 9])
        let archive = BoardArchive(folder: folder)
        await archive.save(saved, for: "BKK_F1")
        await archive.write()
        let next = await BoardArchive(folder: folder).board("BKK_F1")
        #expect(next?.arrivals.map(\.tripId) == ["3.0", "9.0"])
        #expect(next?.arrivals.allSatisfy(\.hasPrediction) == true)
        #expect(await BoardArchive(folder: folder).board("BKK_F2") == nil)
    }

    @Test func oldPredictionsBecomeTimetable() async throws {
        let archive = BoardArchive(folder: nil)
        await archive.save(Self.board(age: 1_200, leavesIn: [-5, 12]), for: "old")
        let old = await archive.board("old")
        #expect(old?.arrivals.contains(where: \.hasPrediction) == false)
        #expect(old?.arrivals.allSatisfy { $0.delayMinutes == nil && $0.status == .unknown } == true)
        #expect(old?.upcoming(Date()).map(\.tripId) == ["12.0"])
    }

    @Test func whatIsNoLongerTrueIsNotShown() async throws {
        let archive = BoardArchive(folder: nil)
        await archive.save(Self.board(age: 1_200, leavesIn: [-15, -5]), for: "left")
        await archive.save(Self.board(age: 1_200, leavesIn: []), for: "empty")
        await archive.save(Self.board(age: 60, leavesIn: []), for: "just empty")
        await archive.save(Self.board(age: 4_000, leavesIn: [5]), for: "too old")
        await archive.save(Self.board(age: 4_000, leavesIn: [5], isTimetable: true), for: "timetable")
        #expect(await archive.board("left") == nil)
        #expect(await archive.board("empty") == nil)
        #expect(await archive.board("just empty") != nil)
        #expect(await archive.board("too old") == nil)
        #expect(await archive.board("timetable")?.arrivals.count == 1)
    }

    @Test func aDamagedFileIsNoTrouble() async throws {
        let folder = try Self.folder()
        try Data("{\"BKK_F1\":".utf8).write(to: folder.appendingPathComponent("boards.json"))
        let archive = BoardArchive(folder: folder)
        #expect(await archive.board("BKK_F1") == nil)
        await archive.save(Self.board(age: 0, leavesIn: [4]), for: "BKK_F1")
        await archive.write()
        #expect(await BoardArchive(folder: folder).board("BKK_F1") != nil)
    }

    @Test func onlyTheLatestStopsAreKept() async throws {
        let archive = BoardArchive(folder: nil)
        for index in 0..<30 { await archive.save(Self.board(age: Double(300 - index), leavesIn: [4]), for: "\(index)") }
        #expect(await archive.board("0") == nil)
        #expect(await archive.board("29") != nil)
    }

    @Test func aBrokenConnectionIsTriedOnceMore() async throws {
        let server = FakeServer { _ in throw URLError(.networkConnectionLost) }
        let transport = RetryingTransport(server)
        var request = URLRequest(url: URL(string: "https://example.com/a")!)
        await #expect(throws: URLError.self) { try await transport.send(request) }
        #expect(server.requests.count == 2)
        // Something that changes the server may have arrived the first time.
        request.httpMethod = "POST"
        await #expect(throws: URLError.self) { try await transport.send(request) }
        #expect(server.requests.count == 3)
        server.handler = { _ in throw URLError(.timedOut) }
        request.httpMethod = "GET"
        await #expect(throws: URLError.self) { try await transport.send(request) }
        #expect(server.requests.count == 4)
    }

    /// What an open page still holds follows the same rule as what comes from the disk.
    @Test func anOldBoardStopsCountingDown() throws {
        let now = Date(), board = Self.board(age: 0, leavesIn: [30])
        #expect(board.arrivals.first?.hasPrediction == true)
        #expect(board.settled(now.addingTimeInterval(590)) == board)
        let old = try #require(board.settled(now.addingTimeInterval(610)).arrivals.first)
        #expect(!old.hasPrediction)
        #expect(old.scheduledArrival == board.arrivals.first?.scheduledArrival)
    }
}
