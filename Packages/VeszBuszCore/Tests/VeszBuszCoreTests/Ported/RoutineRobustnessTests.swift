import Foundation
import Testing
@testable import VeszBuszCore

private func route(_ name: String, _ id: String) -> PresetRouteRef {
    PresetRouteRef(shortName: name, routeId: id)
}
private let kezdo = PresetStopRef(stopId: "BKK_F90145", name: "Telep, Kezdő út", lat: 47.141258, lon: 19.851741)
private let kozepAlight = PresetStopRef(stopId: "BKK_F90218", name: "Közép utca", lat: 47.131487, lon: 19.889132)
private let kozep44 = PresetStopRef(stopId: "STOP_990459_1-F90217", name: "Közép utca")
private let village = PresetStopRef(stopId: "volan_990425_1", name: "Falu, Fő utca", lat: 47.144378, lon: 19.918461)
private let iskola = PresetStopRef(stopId: "BKK_F90886", name: "Iskola", lat: 47.161033, lon: 19.802961)
private let leg44 = PresetLeg(id: "l0_0_0", boardStop: kozep44, alightStop: village, allowedRoutes: [route("44", "volan_44")])
private let leg22 = PresetLeg(
    id: "l0_0", boardStop: kezdo, alightStop: kozepAlight,
    allowedRoutes: [route("22", "BKK_0220"), route("33", "BKK_0330")], next: [leg44]
)
private let leg11 = PresetLeg(
    id: "l0", boardStop: iskola, alightStop: kezdo,
    allowedRoutes: [route("11", "BKK_0110"), route("11A", "BKK_0111")], next: [leg22]
)
private let preset = CommutePreset(id: "P", name: "Ugyanakkor", startStop: iskola, legs: [leg11])
private func board44(_ p: CommutePreset) -> PresetStopRef {
    p.legs.only.next.only.next.only.boardStop
}
private func fix(_ t: Int, _ north: Double, _ accuracy: Double = 10, _ speed: Double? = nil) -> Fix {
    Fix(lat: 47.5 + north / 111_000.0, lon: 19.1, accuracyMeters: accuracy, timeMs: t * 1000, speedMps: speed)
}

@Suite struct RoutineRobustnessTests {
    @Test func regionalStopIdPointsAtTheBkkKerb() {
        #expect(RoutineMatching.coordinateLookupIds("STOP_990459_1-F90217") == ["STOP_990459_1-F90217", "BKK_F90217"])
        #expect(RoutineMatching.coordinateLookupIds("BKK_F90145") == ["BKK_F90145"])
    }
    @Test func missingCoordinatesComeFromTheStopCache() {
        let cached = PresetStopRef(stopId: "BKK_F90217", name: "Közép utca", lat: 47.131586, lon: 19.889238)
        let filled = board44(RoutineMatching.withStopCoordinates(preset, known: [kozep44.stopId: cached]))
        #expect(abs((47.131586) - (filled.lat)) <= 0.0)
        #expect(filled.stopId == "STOP_990459_1-F90217")
    }
    @Test func missingCoordinatesFallBackToTheSameNamedStopTheLastRideGetsOffAt() {
        let filled = board44(RoutineMatching.withStopCoordinates(preset, known: [:]))
        #expect(abs((kozepAlight.lat) - (filled.lat)) <= 0.0)
        #expect(abs((kozepAlight.lon) - (filled.lon)) <= 0.0)
    }
    @Test func standingAtTheTransferFindsThe44NotTheStartStop() {
        let resolved = RoutineMatching.withStopCoordinates(preset, known: [:])
        let (stop, legs) = RoutineMatching.legsBoardingNear(RoutineMatching.allLegs(resolved), lat: 47.13152, lon: 19.88915)!
        #expect(stop.stopId == "STOP_990459_1-F90217")
        #expect(legs.map { $0.id } == ["l0_0_0"])
    }
    @Test func routesAnywhereInTheRoutineAreNeverOffRoutine() {
        #expect(RoutineMatching.usesRoute(preset, routeId: "BKK_0110", shortName: "11"))
        #expect(RoutineMatching.usesRoute(preset, routeId: "BKK_0220", shortName: "22"))
        #expect(!(RoutineMatching.usesRoute(preset, routeId: "BKK_1300", shortName: "130")))
    }
    @Test func gpsJitterOfAStandingPhoneIsNotMovement() {
        // 45 m fixes hopping 80 m back and forth, with bogus speed readings.
        let jitter = [fix(0, 0.0, 45, 4), fix(5, 80.0, 45, 4), fix(10, 0.0, 45, 4), fix(15, 80.0, 45)]
        #expect(!(BoardingDetector.isMoving(jitter)))
        let bus = [fix(0, 0.0, 8, 6), fix(5, 40.0, 8, 7), fix(10, 90.0, 8, 8)]
        #expect(BoardingDetector.isMoving(bus))
    }
    @Test func aBusNextToSomeoneStandingStillIsNotTheirRide() {
        var evidence = CoMovement(hitsNeeded: 2, travelMeters: 100.0)
        #expect(evidence.hit("T1", fix(0, 0.0)) == false)
        #expect(evidence.hit("T1", fix(4, 15.0)) == false)
        #expect(evidence.hit("T1", fix(8, 20.0)) == false)
        // The same fix again adds nothing.
        #expect(evidence.hit("T1", fix(8, 200.0)) == false)
    }
    @Test func travellingWithTheVehicleConfirmsTheRide() {
        var evidence = CoMovement(hitsNeeded: 2, travelMeters: 100.0)
        #expect(evidence.hit("T1", fix(0, 0.0)) == false)
        #expect(evidence.hit("T1", fix(5, 60.0)) == false)
        #expect(evidence.hit("T1", fix(10, 130.0)) == true)
    }
    @Test func anotherVehicleStartsTheEvidenceOver() {
        var evidence = CoMovement(hitsNeeded: 2, travelMeters: 100.0)
        _ = evidence.hit("T1", fix(0, 0.0))
        #expect(evidence.hit("T2", fix(10, 150.0)) == false)
        #expect(evidence.hit("T2", fix(15, 200.0)) == false)
        #expect(evidence.hit("T2", fix(20, 260.0)) == true)
    }
}
