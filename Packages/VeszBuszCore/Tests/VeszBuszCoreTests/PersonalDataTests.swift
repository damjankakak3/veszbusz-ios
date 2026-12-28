import Foundation
import Testing
@testable import VeszBuszCore

/// The rider's own lists and numbers in the database.
@Suite struct PersonalDataTests {
    @Test func favouritesKeepTheOrderTheyWerePutIn() async throws {
        let database = try Database(path: nil)
        for id in ["a", "b", "c"] { try await database.addFavorite(makeStop(id)) }
        try await database.reorderFavorites(["c", "a", "b"])
        #expect(try await database.favorites().map(\.id) == ["c", "a", "b"])
        try await database.addFavorite(makeStop("d"))
        #expect(try await database.favorites().map(\.id) == ["c", "a", "b", "d"])
        try await database.renameFavorite("a", to: "Suli")
        #expect(try await database.favorites().map(\.customName) == [nil, "Suli", nil, nil])
    }

    @Test func routinesKeepTheirOrderThroughAnEdit() async throws {
        let database = try Database(path: nil)
        let stop = PresetStopRef(stopId: "s", name: "S", lat: 47.5, lon: 19)
        let ride = PresetLeg(id: "l", boardStop: stop, alightStop: stop, allowedRoutes: [.init(shortName: "7", routeId: "r")])
        for id in ["a", "b", "c"] { try await database.save(CommutePreset(id: id, name: id, startStop: stop, legs: [ride])) }
        try await database.reorderPresets(["c", "a", "b"])
        try await database.save(CommutePreset(id: "a", name: "Iroda", startStop: stop, legs: [ride]))
        #expect(try await database.presets().map(\.name) == ["c", "Iroda", "b"])
        #expect(try await Set(database.pendingPresets().map(\.id)) == ["a", "b", "c"])
    }

    @Test func recentSearchesAreNewestFirstAndOnlyOnce() async throws {
        let database = try Database(path: nil)
        for id in ["a", "b", "a"] {
            try await database.addRecent(makeStop(id))
            try await Task.sleep(for: .milliseconds(3))
        }
        #expect(try await database.recents().map(\.stop.id) == ["a", "b"])
    }

    @Test func oneTripCountsOnceForItsVehicle() async throws {
        let database = try Database(path: nil)
        let day = 86_400_000, now = Date().epochMs / day * day + 1_000
        func board(_ trip: String?, _ at: Int, vehicle: String?, route: String) async throws {
            _ = try await database.addHistory(TripHistoryRow(
                type: TripEvent.boarded.rawValue, routeShortName: route, stopId: "s", stopName: "S", tripId: trip, timestamp: at,
                vehicleId: vehicle, vehicleLabel: vehicle.map { "Rendszám \($0)" }
            ))
        }
        try await board("t1", now, vehicle: "v", route: "7")
        try await board("t1", now + 60_000, vehicle: "v", route: "7") // found again after getting lost
        try await board("t1", now - day, vehicle: "v", route: "7") // the same trip a day earlier
        try await board("t2", now - 2 * day, vehicle: "v", route: "107")
        try await board("t3", now, vehicle: "w", route: "9")
        try await board(nil, now, vehicle: nil, route: "9")
        let top = try await database.topVehicles()
        #expect(top.map(\.vehicleId) == ["v"])
        #expect(top.first?.count == 3)
        #expect(top.first?.label == "Rendszám v")
        #expect(top.first?.routeShortNames.sorted() == ["107", "7"])
        #expect(try await database.rides(onVehicle: "v").map(\.tripId) == ["t1", "t1", "t1", "t2"])
        #expect(try await database.topRoutes().map(\.name) == ["7", "9", "107"])
    }

    @Test func clearingTakesEverythingOfTheRiderAndLeavesTheStops() async throws {
        let database = try Database(path: nil)
        try await database.save(stops: [makeStop("a", name: "Astoria")])
        try await database.addFavorite(makeStop("a", name: "Astoria"))
        try await database.addRecent(makeStop("a", name: "Astoria"))
        try await database.clearPersonalData()
        #expect(try await database.favorites().isEmpty)
        #expect(try await database.recents().isEmpty)
        #expect(try await database.searchStops("Astoria").map(\.id) == ["a"])
        // The villages must not crowd out the square in the city.
        let villages = (0..<60).map { TransitStop(id: "v\($0)", name: "Abony\($0), Kossuth Lajos út", lat: 47, lon: 19) }
        try await database.save(stops: villages + [
            TransitStop(id: "in", name: "Budapest-Kossuth", lat: 47, lon: 19), TransitStop(id: "square", name: "Kossuth Lajos tér M", lat: 47, lon: 19),
        ])
        #expect(try await database.searchStops("kossuth").prefix(3).map(\.id) == ["square", "in", "v0"])
    }
}
