import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct RegionalTripTests {
    @Test func volanTripIdNamesTheSourceTrip() {
        let trip = RegionalTrip(tripId: "volan_2005_59_20261005_3664761504", routeId: "volan_300", routeShortName: "300")
        #expect(trip == RegionalTrip.coach(routeShortName: "300", sourceBase: "hkir:hkir_2005_59"))
        #expect(RegionalTrip(tripId: "volan_2106_261_20261005", routeId: "volan_422", routeShortName: "422") == RegionalTrip.coach(routeShortName: "422", sourceBase: "hkir:hkir_2106_261"))
    }
    @Test func hevRouteNamesTheLine() {
        #expect(RegionalTrip(tripId: "BKK_H131811_41", routeId: "BKK_H8", routeShortName: "H8") == RegionalTrip.hev(line: "H8"))
    }
    @Test func otherDeparturesAreNotRegional() {
        #expect(RegionalTrip(tripId: "BKK_D232843658", routeId: "BKK_0340", routeShortName: "34") == nil)
        #expect(RegionalTrip(tripId: "BKK_32631_28", routeId: "BKK_S76", routeShortName: "S76") == nil)
        #expect(RegionalTrip(tripId: "volan_x", routeId: "volan_300", routeShortName: "300") == nil)
    }
    @Test func variantsOfACoachTripAmongTheRouteTrips() {
        let route = ["hkir:hkir_2722_53-5", "hkir:hkir_2722_53-6", "hkir:hkir_2722_530-1", "hkir:hkir_2722_5-2"]
        #expect(RegionalTrip.coach(routeShortName: "722", sourceBase: "hkir:hkir_2722_53").variants(route) == ["hkir:hkir_2722_53-5", "hkir:hkir_2722_53-6"])
    }
    @Test func rowShowsWhatARiderPicksADepartureBy() {
        let coach = ["Helyfoglalás nem lehetséges", "Klímás járat", "Alacsonypadlós", "Internet-hozzáférés", "Helyjegy váltható."]
            .map { TrainService(name: $0, fromStopIndex: 0, tillStopIndex: 10) }
        #expect(RegionalTrip.rowFeatures(coach) == [TrainFeature.airConditioning, TrainFeature.lowFloor, TrainFeature.wifi, TrainFeature.seatReservation])
        let hev = [
            "A vonat 2. osztályú kocsikkal közlekedik",
            "Országbérlettel igénybe vehető",
            "A piktogrammal jelölt kocsikban kerékpár szállítható (kocsinként legfeljebb 4 db).",
            "WIFI/Internet szolgáltatást biztosítunk a kijelölt kocsikon.",
            "Budapest-bérlettel igénybe vehető."
        ].map { TrainService(name: $0, fromStopIndex: 0, tillStopIndex: 14) }
        #expect(RegionalTrip.rowFeatures(hev) == [TrainFeature.bike, TrainFeature.wifi])
    }
}
