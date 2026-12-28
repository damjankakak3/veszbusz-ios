import Foundation
import Testing
@testable import VeszBuszCore

private func train(_ tripId: String, _ code: String, _ headsign: String, at: String = "", lat: Double = 47.5, lon: Double = 19.0, description: String? = nil, model: String? = nil) -> ActiveTrain {
    ActiveTrain(
    vehicle: TrackedVehicle(
        vehicleId: "v_\(tripId)",
        tripId: tripId,
        routeId: "BKK_\(code)",
        routeShortName: code,
        routeType: RouteType.rail,
        agencyId: TrainCatalog.mavAgencyId,
        headsign: headsign,
        lat: lat,
        lon: lon,
        closestStopName: at
    ),
    routeDescription: description ?? TrainCatalog.categoryName(code),
    model: model
)
}
private let debrecen = train("ir1", "IR", "Debrecen", at: "Monor", lat: 47.35, lon: 19.44)
private let szeged = train("ic1", "IC", "Szeged", at: "Kecskemét", lat: 46.9, lon: 19.69, model: "Bombardier TRAXX mozdony")
private let vac = train("s70", "S70", "Vác", at: "Göd", lat: 47.69, lon: 19.13, description: "Vác | Budapest-Nyugati")
private let all = [debrecen, szeged, vac]
private func rows(
    _ query: String, _ group: TrainGroup? = nil, station: StationFilter? = nil, info: [String: TrainTripInfo] = [:], user: GeoPt? = nil
) -> [String] {
    TrainListFilter.rows(all, query: query, group: group, info: info, station: station, user: user).map(\.vehicle.tripId)
}

@Suite struct TrainListFilterTests {
    @Test func genericTrainWordsKeepEveryTrain() {
        #expect(rows("vonat").count == 3)
        #expect(rows("MÁV vonatok").count == 3)
    }
    @Test func shortTokensOnlyMatchLineCodes() {
        #expect(rows("ic") == ["ic1"])
        #expect(rows("s7") == ["s70"])
        // "sz" must not pull in Szeged: $0 is the Személyvonat code.
        #expect(rows("sz") == [])
    }
    @Test func categoryWordsAndPlacesMatchWithoutAccents() {
        #expect(rows("intercity") == ["ic1"])
        #expect(rows("interregio") == ["ir1"])
        #expect(rows("kecskemet") == ["ic1"])
        #expect(rows("nyugati") == ["s70"])
        #expect(rows("elovarosi") == ["s70"])
        #expect(rows("traxx") == ["ic1"])
    }
    @Test func everyTokenMustMatch() {
        #expect(rows("IC Szeged") == ["ic1"])
        #expect(rows("IR Szeged") == [])
    }
    @Test func groupChipNarrowsTheList() {
        #expect(rows("", TrainGroup.suburban) == ["s70"])
        #expect(Set(rows("", TrainGroup.longDistance)) == ["ir1", "ic1"])
    }
    @Test func callingPointsFromTripDetailsMatch() {
        let info = ["ic1": TrainTripInfo(originName: "Budapest-Nyugati", delaySeconds: 240, stopNames: ["Budapest-Nyugati", "Cegléd", "Szeged"])]
        #expect(rows("cegled", info: info) == ["ic1"])
    }
    @Test func nearestTrainComesFirstWithLocation() {
        // Rider standing in Monor: the Debrecen IR is a few hundred metres away.
        let result = TrainListFilter.rows(all, query: "", group: nil, info: [:], station: nil, user: GeoPt(lat: 47.351, lon: 19.441))
        #expect(result.first!.vehicle.tripId == "ir1")
        #expect(result.first!.isNear)
        #expect(!(result.last!.isNear))
    }
    @Test func stationModeListsCallingTrainsByTimeThenPassedOnes() {
        let now = Date(epoch: 100_000)
        let station = StationFilter(
            stationName: "Cegléd",
            tokens: ["cegled"],
            calls: [
                "ir1": StationCall(stationName: "Cegléd", time: Date(epoch: now.epochSeconds + 1_200), delaySeconds: 120, passed: false),
                "ic1": StationCall(stationName: "Cegléd", time: Date(epoch: now.epochSeconds - 600), delaySeconds: nil, passed: true),
                "s70": StationCall(stationName: "Cegléd", time: Date(epoch: now.epochSeconds + 300), delaySeconds: 0, passed: false)
            ]
        )
        #expect(rows("Cegléd", station: station) == ["s70", "ir1", "ic1"])
        // Line codes still narrow a station search.
        #expect(rows("IR Cegléd", station: station) == ["ir1"])
    }
    @Test func placeQueryDropsTrainWordsAndCodes() {
        let codes = ["IC", "IR", "S70"]
        #expect(TrainCatalog.placeQuery("IC Szeged", knownShortNames: codes) == "szeged")
        #expect(TrainCatalog.placeQuery("vonat Budapest-Nyugati", knownShortNames: codes) == "budapest nyugati")
        #expect(TrainCatalog.placeQuery("intercity", knownShortNames: codes) == nil)
        #expect(TrainCatalog.placeQuery("s70", knownShortNames: codes) == nil)
    }
    @Test func trainQueryRecognisesCategoryWordsButNotBusLines() {
        #expect(TrainCatalog.isTrainQuery("vonat"))
        #expect(TrainCatalog.isTrainQuery("InterCity"))
        #expect(TrainCatalog.isTrainQuery("zónázó"))
        #expect(!(TrainCatalog.isTrainQuery("107")))
        #expect(!(TrainCatalog.isTrainQuery("Szeged")))
    }
    @Test func categoryNamesAndGroups() {
        #expect(TrainCatalog.categoryName("IR") == "InterRégió")
        #expect(TrainCatalog.categoryName("Z50") == "Zónázó elővárosi vonat")
        #expect(TrainCatalog.group("G43") == TrainGroup.suburban)
        #expect(TrainCatalog.group("Sz") == TrainGroup.longDistance)
        #expect(TrainCatalog.group("S") == TrainGroup.longDistance)
    }
    @Test func delayComesFromTheCallTheVehicleReports() {
        let now = Date(epoch: 10_000)
        func at(_ s: Int) -> Date {
        Date(epoch: s)
    }
        let calls = [
            TrainCallTime(sequence: 1, scheduled: at(9_000), predicted: at(9_100)),
            TrainCallTime(sequence: 2, scheduled: at(10_200), predicted: at(10_440)),
            TrainCallTime(sequence: 3, scheduled: at(11_000), predicted: nil)
        ]
        #expect(TrainListFilter.currentDelaySeconds(calls, vehicleStopSequence: 2, now: now) == 240)
        // No vehicle sequence: the first call not yet due.
        #expect(TrainListFilter.currentDelaySeconds(calls, vehicleStopSequence: nil, now: now) == 240)
        // No prediction there: unknown, not "on time".
        #expect(TrainListFilter.currentDelaySeconds(calls, vehicleStopSequence: 3, now: now) == nil)
    }
    @Test func onlySpacedRunningNumbersAreShown() {
        func plate(_ p: String?) -> String? {
            var train = debrecen
            train.vehicle.licensePlate = p
            return train.readablePlate
        }
        #expect(plate("815 011") == "815 011")
        #expect(plate("918071936747") == nil)
        #expect(plate(nil) == nil)
    }
    @Test func trainNumberMatchesFromThreeDigits() {
        let numbered = train("BKK_2474_43", "S70", "Vác")
        #expect(numbered.trainNumber == "2474")
        let found = TrainListFilter.rows([numbered] + all, query: "247", group: nil, info: [:], station: nil, user: nil)
        #expect(found.map { $0.vehicle.tripId } == ["BKK_2474_43"])
    }
    @Test func extrasAttachByTrainNumber() {
        let numbered = train("BKK_875_74", "IC", "Keszthely")
        let extras = TrainExtras(features: [TrainFeatureInfo(feature: TrainFeature.airConditioning)])
        let row = TrainListFilter.rows([numbered], query: "", group: nil, info: [:], station: nil, user: nil, extras: ["875": extras]).only
        #expect(row.extras == extras)
    }
    @Test func properNameDropsTheNumberAndTheCategoryWords() {
        #expect(TrainCatalog.properName("201 AGRAM - TÓPART InterCity") == "AGRAM - TÓPART")
        #expect(TrainCatalog.properName("149 HORTOBÁGY EuroCity") == "HORTOBÁGY")
        #expect(TrainCatalog.properName("5011 személyvonat") == nil)
        #expect(TrainCatalog.properName("24681 passenger") == nil)
        #expect(TrainCatalog.properName("3058 InterRégió") == nil)
        #expect(TrainCatalog.properName(nil) == nil)
    }
}
