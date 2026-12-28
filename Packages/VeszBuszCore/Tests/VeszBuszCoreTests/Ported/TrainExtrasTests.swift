import Foundation
import Testing
@testable import VeszBuszCore

private func features(_ names: String...) -> [TrainFeature] {
    TrainServiceCatalog.extras(names.map { TrainService(name: $0) }).features.map { $0.feature }
}

@Suite struct TrainExtrasTests {
    @Test func readsTheServiceLinesByText() {
        #expect(features("Klímás járat") == [TrainFeature.airConditioning])
        #expect(features("Étkezőkocsi bisztró-résszel") == [TrainFeature.diningCar])
        #expect(features("Büfészolgáltatás") == [TrainFeature.bistro])
        #expect(features("A vonatban 1. osztályú kocsi is közlekedik") == [TrainFeature.firstClass])
        #expect(features("Kerekesszékes utazásra alkalmas kocsi emelőberendezéssel") == [TrainFeature.wheelchairLift])
        #expect(features("Kerekesszékes utazásra alkalmas kocsi emelőberendezés nélkül") == [TrainFeature.wheelchair])
        #expect(features("Dedikált WC és külön hely a kerekesszék számára") == [TrainFeature.accessibleWC])
        #expect(features("230 V-os csatlakozás") == [TrainFeature.powerSocket])
        #expect(features("Kerékpár nem szállítható") == [TrainFeature.noBike])
        #expect(features("Kerékpárszállító (poggyász)kocsi közlekedik") == [TrainFeature.bike])
        #expect(features("Nemzetközi forgalomban a helyjegy váltása kötelező") == [TrainFeature.seatReservation])
    }
    @Test func lineCarryingNothingUsefulIsDropped() {
        #expect(features("Országos vonat", "business") == [])
    }
    @Test func classesAndLowFloorAreShown() {
        #expect(features("A vonat 2. osztályú kocsikkal közlekedik", "A vonatban 1. osztályú kocsi is közlekedik") == [TrainFeature.firstClass, TrainFeature.secondClass])
        #expect(features("Alacsonypadlós") == [TrainFeature.lowFloor])
    }
    @Test func bikeLimitsBecomeNotes() {
        let hev = TrainServiceCatalog.extras(
            [TrainService(name: "A piktogrammal jelölt kocsikban kerékpár szállítható (kocsinként legfeljebb 4 db).")]
        )
        #expect(hev.features.map { $0.feature } == [TrainFeature.bike])
        #expect(hev.notes == ["Kocsinként legfeljebb 4 kerékpár fér el."])
        let train = TrainServiceCatalog.extras(
            [
                TrainService(
                    name: "Kerékpár a megjelölt helyen szállítható. (Korlátozott férőhely, 6 fő felett az utazást javasoljuk előzetesen bejelenteni.)"
                )
            ]
        )
        #expect(train.notes.only.hasPrefix("Kevés a kerékpárhely"))
    }
    @Test func reservationFreeStretchesShareOneNote() {
        let stops = ["Budapest-Keleti", "Kőbánya-Kispest", "Ceglédbercel", "Cegléd", "Abony", "Szolnok", "Debrecen"]
        let line = "Belföldi utazásra a kijelölt viszonylaton helyjegy váltása nélkül igénybe vehető 2. kocsiosztályon."
        let extras = TrainServiceCatalog.extras(
            [TrainService(name: line, fromStopIndex: 3, tillStopIndex: 4), TrainService(name: line, fromStopIndex: 0, tillStopIndex: 1), TrainService(name: line, fromStopIndex: 3, tillStopIndex: 4)],
            stopNames: stops
        )
        #expect(extras.notes == ["Helyjegy nélkül, 2. osztályon: Budapest-Keleti → Kőbánya-Kispest, Cegléd → Abony"])
    }
    @Test func runningDaysAreReadAsOneLine() {
        let dated = TrainServiceCatalog.extras([], runningDays: ["Közlekedik: IX.16-tól naponta."])
        #expect(dated.runningDays == "Közlekedik: IX.16-tól naponta.")
        #expect(!(dated.isEmpty))
        #expect(TrainServiceCatalog.extras([], runningDays: ["naponta"]).runningDays == "Közlekedik: naponta")
        #expect(TrainServiceCatalog.extras([], runningDays: [" "]).runningDays == nil)
    }
    @Test func strongerFeatureHidesTheWeakerOne() {
        #expect(features("Kerékpár a megjelölt helyen szállítható.Kerékpárhely foglalása kötelező.", "Kerékpár a megjelölt helyen szállítható.") == [TrainFeature.bikeReservation])
        #expect(features("Helyjegy váltható.", "Belföldi forgalomban helyjegy váltása kötelező, nemzetközi forgalomban helyjegy váltható.") == [TrainFeature.seatReservationRequired])
        #expect(features("Minibár", "Étkezőkocsi") == [TrainFeature.diningCar])
    }
    @Test func partialStretchIsNamedAndWholeTripIsNot() {
        let stops = ["Budapest-Déli", "Budapest-Kelenföld", "Székesfehérvár", "Ljubljana"]
        let extras = TrainServiceCatalog.extras(
            [
                TrainService(name: "Klímás járat", fromStopIndex: 0, tillStopIndex: 3),
                TrainService(name: "Budapest-bérlettel igénybe vehető.", fromStopIndex: 0, tillStopIndex: 1)
            ],
            stopNames: stops
        )
        let stretches = Dictionary(uniqueKeysWithValues: extras.features.map { ($0.feature, $0.stretch) })
        #expect(stretches[.airConditioning] == .some(nil))
        #expect(stretches[.budapestPass] == "Budapest-Déli → Budapest-Kelenföld")
    }
    @Test func stopBoundLinesBecomeNotes() {
        let stops = ["Budapest-Déli", "Kelenföld", "Székesfehérvár", "Veszprém"]
        let extras = TrainServiceCatalog.extras(
            [
                TrainService(name: "Csatlakozásra nem vár", fromStopIndex: 2, tillStopIndex: 2),
                TrainService(name: "Csatlakozásra nem vár", fromStopIndex: 3, tillStopIndex: 3),
                TrainService(name: "Külföldi úti cél esetén nemzetközi jegyet kell váltania a teljes útvonalra.", fromStopIndex: 0, tillStopIndex: 3)
            ],
            stopNames: stops
        )
        #expect(extras.notes.first! == "Nem vár csatlakozásra: Székesfehérvár, Veszprém")
        #expect(extras.notes.contains { $0.contains("nemzetközi jegy") })
        #expect(extras.features.isEmpty)
    }
    @Test func listRowShowsOnlyTheEverydayFeatures() {
        let extras = TrainServiceCatalog.extras(
            [TrainService(name: "Klímás járat"), TrainService(name: "Országbérlettel igénybe vehető"), TrainService(name: "Helyjegy váltható.")]
        )
        #expect(extras.listRowFeatures == [TrainFeature.airConditioning])
        #expect(!(extras.isEmpty))
    }
}
