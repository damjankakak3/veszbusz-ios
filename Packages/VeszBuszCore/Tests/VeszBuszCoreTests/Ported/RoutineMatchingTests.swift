import Foundation
import Testing
@testable import VeszBuszCore

// Coordinates roughly 1 km apart along a line, so distances are easy to reason about.
private func stop(_ id: String, _ name: String, _ i: Int) -> PresetStopRef {
    PresetStopRef(stopId: id, name: name, lat: 47.50 + Double(i) * 0.01, lon: 19.10)
}
private let kezdo = stop("S0", "Telep, Kezdő út", 0)
private let hid = stop("S1", "Híd utca", 1)
private let kozep = stop("S2", "Közép utca", 2)
private let hatar = stop("S3", "Határ H", 3)
private let village = stop("S4", "Falu, Fő utca", 4)
private let faluH = stop("S5", "Falu H", 5)
private func route(_ name: String) -> PresetRouteRef {
    PresetRouteRef(shortName: name, routeId: "BKK_\(name)")
}

// 11 → (22/33 → 44 | 33 → H5)
private let to44 = PresetLeg(id: "L44", boardStop: kozep, alightStop: village, allowedRoutes: [route("44")])
private let toH5 = PresetLeg(id: "LH5", boardStop: hatar, alightStop: faluH, allowedRoutes: [route("H5")])
private let leg22or33 = PresetLeg(id: "L22", boardStop: hid, alightStop: kozep, allowedRoutes: [route("22"), route("33")], next: [to44])
private let leg33 = PresetLeg(id: "L33", boardStop: hid, alightStop: hatar, allowedRoutes: [route("33")], next: [toH5])
private let leg11 = PresetLeg(id: "L11", boardStop: kezdo, alightStop: hid, allowedRoutes: [route("11"), route("11A")], next: [leg22or33, leg33])
private let preset = CommutePreset(id: "P", name: "Haza", startStop: kezdo, legs: [leg11])
private func tripStops(_ refs: PresetStopRef...) -> [TransitStop] {
    refs.map { TransitStop(id: $0.stopId, name: $0.name, lat: $0.lat, lon: $0.lon) }
}
private let trip33 = tripStops(stop("X", "Előtte", -3), hid, stop("Y", "Közben", 1).with { $0.lat = 47.515 }, kozep, hatar)

@Suite struct RoutineMatchingTests {
    @Test func allLegsWalksTheTreeParentsFirst() {
        #expect(RoutineMatching.allLegs(preset).map { $0.id } == ["L11", "L22", "L44", "L33", "LH5"])
    }
    @Test func nearestRoutineStopWinsAndBringsEveryLegBoardingThere() {
        let (at, legs) = RoutineMatching.legsBoardingNear(RoutineMatching.allLegs(preset), lat: 47.5105, lon: 19.1001)!
        #expect(at.name == "Híd utca")
        #expect(legs.map { $0.id } == ["L22", "L33"])
        #expect(RoutineMatching.legsBoardingNear(RoutineMatching.allLegs(preset), lat: 47.505, lon: 19.10) == nil)
    }
    @Test func boardingAtHidOnThe33PicksTheFirstGetOffAndOffersToStayOn() {
        let match = RoutineMatching.matchLeg(
            [leg22or33, leg33], routeId: "BKK_33", shortName: "33", tripStops: trip33, currentIndex: 1, boardingNow: true
        )!
        #expect(match.leg.id == "L22") // Közép utca comes before Határ H
        #expect(match.boardIndex == 1)
        #expect(match.alightIndex == 3)

        let stay = RoutineMatching.stayOnOptions(preset, leg: leg22or33, routeId: "BKK_33", shortName: "33", tripStops: trip33, alightIndex: 3)
        #expect(stay.map { $0.leg.id } == ["L33"])
        #expect(stay.only.alightIndex == 4)
    }
    @Test func routeAndDirectionMustFit() {
        // The 22 does not go to Határ: only the Közép utca leg accepts it.
        #expect(RoutineMatching.matchLeg([leg22or33, leg33], routeId: "BKK_22", shortName: "22", tripStops: trip33, currentIndex: 1, boardingNow: true)?.leg.id == "L22")
        // Wrong route entirely.
        #expect(RoutineMatching.matchLeg([leg22or33, leg33], routeId: "BKK_7", shortName: "7", tripStops: trip33, currentIndex: 1, boardingNow: true) == nil)
        // Opposite direction: Közép utca before Híd.
        let reversed = Array(trip33.reversed())
        #expect(RoutineMatching.matchLeg([leg22or33], routeId: "BKK_33", shortName: "33", tripStops: reversed, currentIndex: 1, boardingNow: true) == nil)
    }
    @Test func alreadyRidingMatchesMidLegButNotPastTheGetOff() {
        // Started the routine two stops after boarding: still on the Közép utca leg.
        #expect(RoutineMatching.matchLeg([leg22or33], routeId: "BKK_33", shortName: "33", tripStops: trip33, currentIndex: 2, boardingNow: false)?.leg.id == "L22")
        // One stop past the board stop is still within the boarding slack.
        #expect(RoutineMatching.matchLeg([leg22or33], routeId: "BKK_33", shortName: "33", tripStops: trip33, currentIndex: 2, boardingNow: true)?.leg.id == "L22")
        // Already at Közép utca: that leg is over.
        #expect(RoutineMatching.matchLeg([leg22or33], routeId: "BKK_33", shortName: "33", tripStops: trip33, currentIndex: 3, boardingNow: false) == nil)
    }
    @Test func siblingsAreTheOtherChoicesAtTheSameStop() {
        #expect(RoutineMatching.siblings(preset, of: leg22or33).map { $0.id } == ["L33"])
        #expect(RoutineMatching.siblings(preset, of: leg11).isEmpty)
    }
    @Test func anotherKerbCloseByKeepsItsOwnLegs() {
        // Two routine board stops 100 m apart, same route, different get-off stops.
        let kerbA = PresetStopRef(stopId: "BKK_A1", name: "Híd utca", lat: 47.51, lon: 19.10)
        let kerbB = PresetStopRef(stopId: "BKK_B2", name: "Híd utca (Kezdő út)", lat: 47.5109, lon: 19.10)
        let fromA = PresetLeg(id: "LA", boardStop: kerbA, alightStop: kozep, allowedRoutes: [route("33")])
        let fromB = PresetLeg(id: "LB", boardStop: kerbB, alightStop: hatar, allowedRoutes: [route("33")])
        let (stop, legs) = RoutineMatching.legsBoardingNear([fromA, fromB], lat: kerbA.lat, lon: kerbA.lon)!
        #expect(stop.stopId == "BKK_A1")
        #expect(legs.map { $0.id } == ["LA"])
    }
    @Test func aStationAndItsStopStillGroupTogether() {
        let station = PresetStopRef(stopId: "BKK_CS090963", name: "Híd utca", lat: 47.51, lon: 19.10)
        let kerb = PresetStopRef(stopId: "BKK_090963", name: "Híd utca", lat: 47.5101, lon: 19.10)
        let a = PresetLeg(id: "LA", boardStop: station, alightStop: kozep, allowedRoutes: [route("33")])
        let b = PresetLeg(id: "LB", boardStop: kerb, alightStop: hatar, allowedRoutes: [route("33")])
        let (_, legs) = RoutineMatching.legsBoardingNear([a, b], lat: station.lat, lon: station.lon)!
        #expect(legs.map { $0.id } == ["LA", "LB"])
    }
}

private let stop = PresetStopRef(stopId: "S", name: "Híd utca", lat: 47.5000, lon: 19.1000)
private let now = Date(epoch: 1_790_000_000)
private func fix(_ lat: Double, _ t: Int, speed: Double? = nil, acc: Double = 10) -> Fix {
    Fix(lat: lat, lon: 19.1000, accuracyMeters: acc, timeMs: t, speedMps: speed)
}
private func bus(_ lat: Double, age: Int = 10) -> TrackedVehicle {
    TrackedVehicle(
    vehicleId: "V", tripId: "T", routeId: "BKK_33", lat: lat, lon: 19.1000,
    lastUpdate: Date(epoch: now.epochSeconds - age)
)
}

@Suite struct BoardingDetectorTests {
    @Test func movingNeedsSpeedOrGroundCovered() {
        #expect(!(BoardingDetector.isMoving([fix(47.5, 0, speed: 1), fix(47.5, 5_000, speed: 1.2)])))
        #expect(BoardingDetector.isMoving([fix(47.5, 0, speed: 5), fix(47.501, 5_000, speed: 6)]))
        #expect(BoardingDetector.isMoving([fix(47.5, 0), fix(47.501, 15_000)])) // ~110 m in 15 s
    }
    @Test func standingAtTheStopNextToABusIsNotBoarding() {
        #expect(BoardingDetector.coMovingVehicle(fix(47.5001, 0), moving: false, stop: stop, vehicles: [bus(47.5006)], now: now) == nil)
    }
    @Test func leavingWithTheBusIsBoarding() {
        let user = fix(47.5020, 0, speed: 7) // ~220 m down the road
        #expect(BoardingDetector.coMovingVehicle(user, moving: true, stop: stop, vehicles: [bus(47.5024)], now: now)?.vehicleId == "V")
    }
    @Test func staleFeedsAndFarBusesDoNotMatch() {
        let user = fix(47.5020, 0, speed: 7)
        #expect(BoardingDetector.coMovingVehicle(user, moving: true, stop: stop, vehicles: [bus(47.5024, age: 600)], now: now) == nil)
        #expect(BoardingDetector.coMovingVehicle(user, moving: true, stop: stop, vehicles: [bus(47.5060)], now: now) == nil)
        #expect(BoardingDetector.coMovingVehicle(fix(47.5020, 0, speed: 7, acc: 200), moving: true, stop: stop, vehicles: [bus(47.5024)], now: now) == nil)
    }
    @Test func overshotStopRequiresPhoneToSeparateFromVehicle() {
        let start = now.epochMs - 30_000
        let atStop = [fix(47.5001, start + 15_000, speed: 0), fix(47.5002, start + 25_000, speed: 0)]
        let leftStopWalking = atStop + [fix(47.5010, start + 30_000, speed: 1.5)]
        let farBus = bus(47.5050)
        #expect(BoardingDetector.separatedAtDestination(atStop, stop: stop, vehicle: farBus, rideStartedMs: start + 10_000, now: Date(epochMs: start + 30_000)))
        #expect(BoardingDetector.separatedAtDestination(leftStopWalking, stop: stop, vehicle: farBus, rideStartedMs: start + 10_000, now: Date(epochMs: start + 30_000)))
        #expect(!(BoardingDetector.separatedAtDestination(atStop, stop: stop, vehicle: bus(47.5004), rideStartedMs: start + 10_000, now: Date(epochMs: start + 30_000))))
        #expect(!(BoardingDetector.separatedAtDestination(atStop, stop: stop, vehicle: bus(47.5050, age: 600), rideStartedMs: start + 10_000, now: Date(epochMs: start + 30_000))))
        #expect(!(BoardingDetector.separatedAtDestination(atStop, stop: stop, vehicle: farBus, rideStartedMs: start + 20_000, now: Date(epochMs: start + 60_000))))
        #expect(!(BoardingDetector.separatedAtDestination(
            [fix(47.5025, start + 15_000, speed: 0), fix(47.5030, start + 25_000, speed: 0)],
            stop: stop, vehicle: farBus, rideStartedMs: start + 10_000, now: Date(epochMs: start + 30_000)
        )))
    }
    @Test func anOldRidesFastFixesDoNotMakeAStandingPhoneMove() {
        // Two fast samples from the bus, then a minute later a still fix at the stop.
        let fixes = [
            Fix(lat: 47.50, lon: 19.10, accuracyMeters: 10, timeMs: 0, speedMps: 8),
            Fix(lat: 47.5003, lon: 19.10, accuracyMeters: 10, timeMs: 3_000, speedMps: 8),
            Fix(lat: 47.5005, lon: 19.10, accuracyMeters: 10, timeMs: 63_000, speedMps: 0)
        ]
        #expect(!(BoardingDetector.isMoving(fixes)))
        #expect(BoardingDetector.isMoving(Array(fixes.prefix(2))))
    }
}
