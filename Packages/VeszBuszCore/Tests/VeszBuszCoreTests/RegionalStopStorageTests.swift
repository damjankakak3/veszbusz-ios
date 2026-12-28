import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct RegionalStopStorageTests {
    /// Stops outside Budapest are kept for the favourites, but have their own search.
    @Test func aRegionalStopIsNotFoundAmongBudapestOnes() async throws {
        let database = try Database(path: nil)
        var regional = makeStop("hkir_1", 46.25, name: "Szeged, Mars tér")
        regional.routeShortNames = ["7"]
        try await database.addRecent(regional)
        #expect(try await database.stops(["hkir_1"]).count == 1)
        #expect(try await database.searchStops("Szeged").isEmpty)
        #expect(try await database.anyStop(servingRoute: "7") == nil)

        var local = makeStop("BKK_1", 47.5, name: "Szegedi út")
        local.routeShortNames = ["7"]
        try await database.save(stops: [local])
        #expect(try await database.searchStops("Szeged").map(\.id) == ["BKK_1"])
        #expect(try await database.anyStop(servingRoute: "7")?.id == "BKK_1")
    }
}
