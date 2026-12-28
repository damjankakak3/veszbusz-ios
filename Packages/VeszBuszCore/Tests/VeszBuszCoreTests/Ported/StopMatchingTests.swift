import Foundation
import Testing
@testable import VeszBuszCore

// Határ H: the station id BKK answers departures for, and the HÉV
// platform a trip actually calls at, ~100 m apart.
private let stationId = "BKK_CS090963"
private let stationLat = 47.1198
private let stationLon = 19.9186
private let platformId = "BKK_19828293"
private let platformLat = 47.1189
private let platformLon = 19.9187

@Suite struct StopMatchingTests {
    @Test func identicalIdsMatch() {
        #expect(StopMatching.isSameStop("BKK_F90217", "Közép utca", 47.0, 19.0, "BKK_F90217", "Közép utca", 47.0, 19.0))
    }
    @Test func aStationIdMatchesThePlatformATripCallsAt() {
        #expect(StopMatching.isSameStop(
                platformId, "Határ", platformLat, platformLon,
                stationId, "Határ H", stationLat, stationLon
            ))
    }
    @Test func theCSPrefixFormMatchesItsPlainStopEvenWithoutCoordinates() {
        #expect(StopMatching.isSameStop("BKK_CS090963", "", 0.0, 0.0, "BKK_090963", "", 0.0, 0.0))
    }
    @Test func aVolanStopMatchesTheBKKStopAtTheSameKerb() {
        // Közép utca: BKK_F90217 and volan_990459_1 are the same kerb, zero
        // metres apart, and the coach side prefixes the settlement.
        #expect(StopMatching.isSameStop(
                "volan_990459_1", "Budapest, Közép utca", 47.131586, 19.889238,
                "BKK_F90217", "Közép utca", 47.131586, 19.889238
            ))
    }
    @Test func aFavouriteSavedWithoutCoordinatesStillMatchesByName() {
        #expect(StopMatching.isSameStop(
                "volan_990459_1", "Budapest, Közép utca", 47.131586, 19.889238,
                "BKK_F90217", "Közép utca", 0.0, 0.0
            ))
    }
    @Test func stopsAFewHundredMetresApartDoNotMatch() {
        #expect(!(StopMatching.isSameStop(
                "BKK_F90217", "Közép utca", 47.1265, 19.8385,
                "BKK_F90347", "Rét utca", 47.1290, 19.8330
            )))
    }
    @Test func differentStopsWithoutCoordinatesDoNotMatch() {
        #expect(!(StopMatching.isSameStop("BKK_F90217", "Közép utca", 0.0, 0.0, "BKK_F90347", "Rét utca", 0.0, 0.0)))
    }
}
