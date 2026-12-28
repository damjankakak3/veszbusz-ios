import Foundation
import Testing
@testable import VeszBuszCore

private func model(_ label: String) -> VehicleModel {
    VehicleModel(label)!
}

// Sources: BKV fleet pages (Volvo 7900H), BKV 2008 (Combino retrofit), kozlekedotomeg.hu 2021
// (of ~1450 BKV + ArrivaBus buses only the old Ikarus lack air conditioning; no Tátra, Ganz,
// TW 6000 or cogwheel car has $0).

@Suite struct VehicleModelTests {
    @Test func airConditionedFleet() {
        [
            "MERCEDES Citaro C2 K maximidi (bérelt)",
            "Mercedes-Benz Citaro C2G (C2-C4 szerz)",
            "Mercedes Conecto 2 szóló busz (bérelt)",
            "Mercedes ConectoG 2 csukl. busz (bérelt)",
            "MERCEDES Conecto G 3 csuklós busz(Volán)",
            "MERCEDES Conecto csuklós",
            "MERCEDES Conecto szóló (BKV)",
            "MERCEDES Citaro O 530 (BKV spec.)",
            "MERCEDES O530 Citaro G csuklós autóbusz",
            "Volvo 7700A típusú csuklós autóbusz",
            "Volvo hibrid szóló (BKV, 3 ajt) autóbusz",
            "VanHool  NewAG300 csuklós autóbusz",
            "VanHool A330 CNG típusú szóló autóbusz",
            "MAN Lions City A21 (ArrivaBus)",
            "MAN Lions City 12 szóló (3 ajtós)",
            "MAN Lions City C18 csuklós autóbusz",
            "Modulo M108d szóló autóbusz (rend.tart.)",
            "Karsan ATAK típusú midi autóbusz",
            "Ikarus 127V típusú szóló autóbusz",
            "4. gen. SOLARIS Trollino 18 trolibusz",
            "SKODA-SOLARIS Trollino 12 szóló tr.",
            "Siemens Combino",
            "CAF 5 modulos szerelvény",
            "Stadler Flirt motorvonat",
            "Stadler Kiss emeletes motorvonat"
        ].forEach { #expect(model($0).airConditioned) }
    }
    @Test func noAirConditioningOrNotKnown() {
        [
            "Tátra T5C5K",
            "Ganz csuklós",
            "KCSV7 Korszerűsített Ganz",
            "TW 6000",
            "Fogaskerekű motorkocsi",
            "Ikarus 280 csuklós nosztalgia autóbusz",
            "Ikarus 412-es típusú trolibusz",
            "GANZ-SOLARIS Trollino 12 trolibusz",
            "MXA-PXXVIIIA-MXA",
            // Volán coaches: the fleet count above does not cover them
            "VOLVO 7700",
            "MAN LIONS CITY A21",
            "Valami Ismeretlen Busz"
        ].forEach { #expect(!(model($0).airConditioned)) }
    }
    @Test func tramsAreNotTakenForBuses() {
        #expect(model("CAF 5 modulos szerelvény").shortName == "CAF")
        #expect(model("CAF 9 modulos szerelvény").shortName == "CAF")
        #expect(model("Siemens Combino").shortName == "Combino")
    }
    @Test func batteryBusesAreMarkedTrolleybusesAndTramsAreNot() {
        #expect(model("BYD eBus B12 szóló autóbusz").electricBus)
        #expect(model("BYD eBus B19 csuklós autóbusz").electricBus)
        #expect(model("Mercedes-Benz eCitaro").electricBus)
        #expect(model("Mercedes-Benz eCitaro").shortName == "eCitaro")
        #expect(model("MODULO Medio C68E midi autóbusz").electricBus)
        #expect(!(model("Modulo M108d szóló autóbusz").electricBus))
        #expect(!(model("4. gen. SOLARIS Trollino 12 trolibusz").electricBus))
        #expect(!(model("CAF 5 modulos szerelvény").electricBus))
        #expect(!(model("Mercedes-Benz Citaro C2G (C2-C4 szerz)").electricBus))
    }
    @Test func displayNameDropsOperatorNotes() {
        #expect(model("Volvo 7700A típusú csuklós autóbusz").displayName == "Volvo 7700A csuklós")
        #expect(model("MERCEDES Citaro C2 K maximidi (bérelt)").displayName == "Mercedes Citaro C2 K maximidi")
        #expect(model("Mercedes-Benz Citaro C2G (C2-C4 szerz)").displayName == "Mercedes-Benz Citaro C2G")
        #expect(model("Valami Ismeretlen Busz").shortName == "Valami Ismeretlen")
    }
    /// Labels on the road on 2026-12-25.
    @Test(arguments: [
        ("MAN Lions City 12 CNG  autóbusz (Volán)", "MAN Lions City 12 CNG"),
        ("MAN LIONS CITY A23 G", "MAN Lions City A23 G"),
        ("Mercedes ConectoG 2 csukl. busz (bérelt)", "Mercedes Conecto G 2 csuklós"),
        ("MERCEDES Conecto G 3 csuklós busz(Volán)", "Mercedes Conecto G 3 csuklós"),
        ("4. gen. SOLARIS Trollino 18 trolibusz", "Solaris Trollino 18"),
        ("SKODA-SOLARIS Trollino 18 csuklós tr.", "Skoda-Solaris Trollino 18 csuklós"),
        ("Karsan ATAK típusú midi autóbusz", "Karsan ATAK midi"),
        ("CAF 5 modulos szerelvény", "CAF 5 modulos"),
        ("VanHool A330 CNG típusú szóló autóbusz", "Van Hool A330 CNG"),
        ("MXA-PXXVIIIA-MXA-MXAK-PXXVIIIAK-MXAK", "MXA-PXXVIIIA-MXA-MXAK-PXXVIIIAK-MXAK"),
        ("KCSV7 Korszerűsített Ganz", "KCSV7 Korszerűsített Ganz"),
        ("autóbusz", "autóbusz"),
    ])
    func displayNameReadsCalmly(label: String, name: String) {
        #expect(model(label).displayName == name)
    }
    @Test func noLabelNoModel() {
        #expect(VehicleModel(nil) == nil)
        #expect(VehicleModel("  ") == nil)
    }
}
