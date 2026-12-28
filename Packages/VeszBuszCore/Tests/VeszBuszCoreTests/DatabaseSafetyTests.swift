import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct DatabaseSafetyTests {
    private func bkk(_ ids: String...) -> [TransitStop] { ids.map { TransitStop(id: "BKK_\($0)", name: "Megálló \($0)", lat: 47.5, lon: 19) } }

    @Test func aDamagedFileIsPutAsideAndAnEmptyOneOpens() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("db").path
        try Data(String(repeating: "ez nem adatbázis ", count: 300).utf8).write(to: URL(fileURLWithPath: path))
        let (database, isNew) = try Database.opening(path)
        #expect(isNew)
        try await database.addFavorite(makeStop("x", 47.5, 19))
        #expect(FileManager.default.fileExists(atPath: path + ".damaged"))
        // A sound file is left alone.
        let (again, isNewAgain) = try Database.opening(path)
        #expect(!isNewAgain)
        #expect(try await again.favoritesForSync().map(\.stopId) == ["x"])
    }

    @Test func closedStopsLeaveTheSearchButNotTheFavourites() async throws {
        let database = try Database(path: nil)
        try await database.replaceStops(bkk("1", "2", "3", "4", "5"))
        try await database.save(stops: [TransitStop(id: "hkir_1", name: "Vidéki megálló", lat: 47, lon: 18)])
        try await database.addFavorite(bkk("5")[0])
        try await database.replaceStops(bkk("1", "2", "3"))
        let left = try await database.stops(["BKK_1", "BKK_2", "BKK_3", "BKK_4", "BKK_5", "hkir_1"])
        #expect(left.keys.sorted() == ["BKK_1", "BKK_2", "BKK_3", "BKK_5", "hkir_1"])
        // An answer cut short removes nothing.
        try await database.replaceStops(bkk("1"))
        #expect(try await database.stop("BKK_3") != nil)
    }

    @Test func aRideOnItsWayToTheServerCannotBeTakenBack() async throws {
        let database = try Database(path: nil)
        let id = try await database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "x", stopName: "X", timestamp: 5))
        _ = try await database.historyForSync(limit: 10)
        #expect(try await database.removeUnsyncedHistory(id) == false)
        await database.uploadEnded()
        #expect(try await database.removeUnsyncedHistory(id))
    }

    @Test func nothingUnsentIsCleared() async throws {
        let database = try Database(path: nil)
        let id = try await database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "x", stopName: "X", timestamp: 5))
        #expect(try await database.clearPersonalData(onlyUploaded: true) == false)
        #expect(try await database.pendingHistoryCount == 1)
        _ = try await database.removeUnsyncedHistory(id)
        #expect(try await database.clearPersonalData(onlyUploaded: true))
    }
}
