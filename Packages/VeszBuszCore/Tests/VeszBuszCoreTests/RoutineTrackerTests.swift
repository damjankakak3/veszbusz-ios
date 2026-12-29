import Foundation
import Testing
@testable import VeszBuszCore

/// Records what it was asked and answers with one departure per leg, now.
private final class FakePlanner: RoutinePlanning, @unchecked Sendable {
    private let lock = NSLock()
    private var _transfers: [TransferArrival] = []
    let departure: Date
    var tripId: @Sendable (PresetLeg) -> String = { "trip-\($0.id)" }
    var sequence: @Sendable (PresetLeg) -> Int? = { _ in nil }

    init(departure: Date) { self.departure = departure }

    var transfers: [TransferArrival] { lock.withLock { _transfers } }

    func plan(_ preset: CommutePreset, now: Date, mode: RoutinePlanMode, incoming: TransferArrival?) async -> PresetEvaluation {
        if let incoming { lock.withLock { _transfers.append(incoming) } }
        return PresetEvaluation(
            presetId: preset.id, evaluatedAt: now, startAt: now, branches: [], failures: [],
            nextDepartures: preset.legs.map { leg in
                BranchStep(
                    legId: leg.id, boardStop: leg.boardStop, alightStop: leg.alightStop,
                    routeShortName: leg.allowedRoutes[0].shortName, routeId: leg.allowedRoutes[0].routeId, routeColor: nil,
                    headsign: "End", tripId: tripId(leg), departure: departure, arrival: departure.addingTimeInterval(600),
                    waitSecondsBefore: 0, live: true, tight: false, stopCount: 1, boardStopSequence: sequence(leg)
                )
            }
        )
    }
}

private let start = PresetStopRef(stopId: "start", name: "Start", lat: 47.48, lon: 19.1)
private let kerbB = PresetStopRef(stopId: "b", name: "Platform B", lat: 47.5, lon: 19.1)
private let kerbC = PresetStopRef(stopId: "c", name: "Platform C", lat: 47.501, lon: 19.1)
private let end = PresetStopRef(stopId: "end", name: "End", lat: 47.53, lon: 19.1)
private let fromB = PresetLeg(id: "b-leg", boardStop: kerbB, alightStop: end, allowedRoutes: [.init(shortName: "B", routeId: "route-b")])
private let fromC = PresetLeg(id: "c-leg", boardStop: kerbC, alightStop: end, allowedRoutes: [.init(shortName: "C", routeId: "route-c")])
private let first = PresetLeg(
    id: "first", boardStop: start, alightStop: kerbB, allowedRoutes: [.init(shortName: "A", routeId: "route-a")], next: [fromB, fromC]
)
private let home = CommutePreset(id: "p", name: "Home", startStop: start, legs: [first])
private let routeB = TransitRoute(id: "route-b", shortName: "B")
private let routeC = TransitRoute(id: "route-c", shortName: "C")

private func stop(_ ref: PresetStopRef) -> TransitStop { makeStop(ref.stopId, ref.lat, ref.lon, name: ref.name) }

private func leg(
    _ leg: PresetLeg, id: String? = nil, board: PresetStopRef? = nil, alight: PresetStopRef? = nil, next: [PresetLeg]? = nil
) -> PresetLeg {
    var copy = leg
    copy.id = id ?? leg.id
    copy.boardStop = board ?? leg.boardStop
    copy.alightStop = alight ?? leg.alightStop
    copy.next = next ?? leg.next
    return copy
}

private func routine(_ legs: [PresetLeg]) -> CommutePreset {
    CommutePreset(id: "p", name: "Home", startStop: legs[0].boardStop, legs: legs)
}

@MainActor
private final class Fixture {
    let time = VirtualClock()
    let rides = FakeRides()
    let platform = FakePlatform()
    let planner: FakePlanner
    let database: Database
    let tracker: RideTracker
    let session: RoutineTracker

    init(_ preset: CommutePreset = home) async throws {
        planner = FakePlanner(departure: time.now)
        database = try Database(path: ":memory:")
        try await database.save(preset)
        tracker = RideTracker(rides: rides, database: database, platform: platform, clock: time.clock)
        session = RoutineTracker(
            tracker: tracker, rides: rides, planner: planner, database: database,
            pins: PinnedRoutineStore(store: MemoryStore(), clock: time.clock), platform: platform, clock: time.clock
        )
        let now = time.now
        for (leg, route) in [(fromB, routeB), (fromC, routeC)] {
            rides.journeys["trip-\(leg.id)"] = makeJourney(
                "trip-\(leg.id)", route: route, stops: [(stop(leg.boardStop), now), (stop(end), now.addingTimeInterval(600))]
            )
        }
        platform.fix = Fix(lat: kerbB.lat, lon: kerbB.lon, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 0)
    }

    var state: RoutineTrackingState { get throws { try #require(session.state) } }

    var waiting: RoutinePhase.Waiting {
        get throws {
            guard case .waiting(let phase) = try state.phase else { throw Unexpected(phase: "\(try state.phase)") }
            return phase
        }
    }

    var riding: RoutinePhase.Riding {
        get throws {
            guard case .riding(let phase) = try state.phase else { throw Unexpected(phase: "\(try state.phase)") }
            return phase
        }
    }

    struct Unexpected: Error { let phase: String }

    func begin() async throws {
        try await session.start("p")
        await time.advance(seconds: 7)
    }

    /// Stands at a place; every later position request finds the phone there.
    func stand(_ lat: Double, _ lon: Double, accuracy: Double = 10) {
        platform.fix = nil
        let fix = Fix(lat: lat, lon: lon, accuracyMeters: accuracy, timeMs: time.nowMs, speedMps: 0)
        tracker.note(fix)
        platform.fix = fix
    }

    func walk(to stop: PresetStopRef) async { await walk(to: stop.lat, stop.lon) }

    /// A minute later at another place, so it does not look like a ride there.
    func walk(to lat: Double, _ lon: Double) async {
        platform.fix = nil
        await time.advance(seconds: 65)
        for _ in 0..<6 {
            stand(lat, lon)
            await time.advance(seconds: 5)
        }
    }

    /// Positions `meters` north of `origin`, 10 m/s, one every four seconds.
    func ride(from origin: PresetStopRef, meters: [Double], each: () throws -> Void = {}) async throws {
        platform.fix = nil
        for distance in meters {
            await time.advance(seconds: 4)
            tracker.note(Fix(
                lat: origin.lat + distance / 111_195, lon: origin.lon, accuracyMeters: 10, timeMs: time.nowMs, speedMps: 10
            ))
            await time.settle()
            try each()
        }
        await time.advance(seconds: 4)
    }

    var boardings: [TripHistoryRow] { get async throws { try await database.boardings() } }
}

extension TimedTests {
@MainActor @Suite struct RoutineTrackerTests {
    @Test func walkingToAnotherPlatformAndBackKeepsBothChoices() async throws {
        let f = try await Fixture()
        try await f.begin()
        #expect(try f.waiting.legs == [fromB])

        await f.walk(to: kerbC)
        #expect(try f.waiting.stop == kerbC)
        #expect(try f.waiting.legs == [fromC])
        #expect(try Set(f.waiting.choices.map(\.id)) == [fromB.id, fromC.id])
        #expect(try f.state.evaluation?.nextDepartures.map(\.legId) == [fromC.id])

        await f.walk(to: kerbB)
        #expect(try f.waiting.stop == kerbB)
        #expect(try f.waiting.legs == [fromB])
        #expect(try f.state.noLiveDepartures.map(\.legId) == [fromB.id])
    }

    @Test func gpsWobblingTowardsANearbyKerbDoesNotSwitchTheWait() async throws {
        let f = try await Fixture()
        try await f.begin()
        // 60 m from B, 51 m from C: nearer to C, but not clearly.
        await f.walk(to: kerbB.lat + 60 / 111_195, kerbB.lon)
        #expect(try f.waiting.stop == kerbB)
        await f.walk(to: kerbC)
        #expect(try f.waiting.stop == kerbC)
    }

    @Test func ridingPastAnotherKerbStaysTheRideFromTheFirst() async throws {
        let f = try await Fixture()
        try await f.begin()
        // The B line runs north from kerb B, right past kerb C (111 m on).
        try await f.ride(from: kerbB, meters: [20, 60, 100, 140, 180, 220, 260, 300, 340]) {
            if case .waiting(let phase) = try f.state.phase { #expect(phase.stop == kerbB) }
        }
        #expect(try f.riding.leg.id == fromB.id)
        #expect(try f.riding.scheduleOnly)
    }

    @Test func onboardMatcherRecognisesARideFromAnotherKerb() async throws {
        let f = try await Fixture()
        try await f.begin()
        let vehicle = { (lat: Double) in
            TrackedVehicle(
                vehicleId: "v", tripId: "trip-c-leg", routeId: "route-c", routeShortName: "C", lat: lat, lon: 19.1, lastUpdate: f.time.now
            )
        }
        f.rides.journeys["trip-c-leg"]?.vehicle = vehicle(kerbC.lat)
        f.platform.fix = nil
        for meters in [20.0, 100, 180, 260, 340] {
            await f.time.advance(seconds: 4)
            let lat = kerbB.lat + meters / 111_195
            f.rides.onboardVehicles = [vehicle(lat)]
            f.tracker.note(Fix(lat: lat, lon: 19.1, accuracyMeters: 10, timeMs: f.time.nowMs, speedMps: 10))
            await f.time.settle()
        }
        await f.time.advance(seconds: 4)
        #expect(try f.riding.leg.id == fromC.id)
        #expect(try !f.riding.scheduleOnly)
        // Noticed late, still recorded from the leg's own board stop.
        #expect(try f.riding.boardIndex == 0)
        #expect(f.tracker.boardIndex == 0)
        #expect(try await f.boardings.map(\.tripId) == ["trip-c-leg"])
    }

    @Test func missingGpsDoesNotFinishAWaitWithAnOnwardLeg() async throws {
        let f = try await Fixture()
        try await f.begin()
        f.stand(kerbB.lat, kerbB.lon, accuracy: 400)
        await f.time.advance(seconds: 190)
        #expect(try f.waiting.stop == kerbB)
        #expect(try f.state.noLocation)
    }

    @Test func predictionWithoutAVehicleAllowsManualBoarding() async throws {
        let f = try await Fixture()
        try await f.begin()
        let state = try f.state
        #expect(state.evaluation?.nextDepartures.first?.live == true)
        let fallback = try #require(state.noLiveDepartures.first)
        // Nobody knows whether it has left: the card must not say that it is here.
        var timetable = state
        for index in timetable.evaluation?.nextDepartures.indices ?? 0..<0 { timetable.evaluation?.nextDepartures[index].live = false }
        #expect(timetable.display(now: fallback.departure.addingTimeInterval(60))?.departures.first?.isLate == true)
        #expect(timetable.display(now: fallback.departure.addingTimeInterval(-60))?.departures.first?.isLate == false)
        #expect(fallback.boardableWithoutLive(now: f.time.now))
        // The stop's list keeps the prediction, the button still has to show.
        #expect(state.nextDepartures([fromB.id]).first?.live == true)
        #expect(state.manualBoardingCandidates([fromB.id], now: f.time.now).map(\.tripId) == [fallback.tripId])
        #expect(f.platform.displays.last??.boarding?.tripId == fallback.tripId)

        await f.session.confirmBoarded(fallback.tripId)
        #expect(try f.riding.leg.id == fromB.id)
        #expect(try f.riding.scheduleOnly)
        #expect(f.tracker.journey?.scheduleOnly == true)
    }

    @Test func aRideThatNeverEndsStopsTheRoutine() async throws {
        let f = try await Fixture()
        let now = f.time.now
        // Four hours by the timetable: outlives the three hour minimum, not forever.
        f.rides.journeys["trip-b-leg"] = makeJourney(
            "trip-b-leg", route: routeB, stops: [(stop(kerbB), now), (stop(end), now.addingTimeInterval(4 * 3_600))]
        )
        try await f.begin()
        await f.session.confirmBoarded("trip-b-leg")
        // The phone stays at the stop, so the arrival is never confirmed.
        f.stand(kerbB.lat, kerbB.lon)
        await f.time.advance(seconds: 3 * 3_600 + 60)
        #expect(try f.riding.leg.id == fromB.id)
        for _ in 0..<130 {
            f.stand(kerbB.lat, kerbB.lon)
            await f.time.advance(seconds: 60)
        }
        #expect(f.session.state == nil)
        #expect(f.session.lastEnd == .stopped)
        #expect(f.platform.displays.last == .some(nil))
    }

    @Test func freshVehicleIsNoTimetableFallbackButAStaleOneIs() async throws {
        for (age, expected) in [(0.0, []), (300, ["trip-b-leg"])] {
            let f = try await Fixture()
            f.rides.vehicles["trip-b-leg"] = TrackedVehicle(
                vehicleId: "v", tripId: "trip-b-leg", routeId: "route-b", lat: kerbB.lat, lon: kerbB.lon,
                lastUpdate: f.time.now.addingTimeInterval(-age)
            )
            try await f.begin()
            #expect(try f.state.noLiveDepartures.map(\.tripId) == expected)
        }
    }

    @Test func lateLookupCannotRestoreDeparturesOfThePreviousPlatform() async throws {
        let f = try await Fixture()
        let gate = Gate()
        f.rides.vehicleGate = { if $0 == "trip-b-leg" { await gate.wait() } }
        try await f.begin()
        await f.walk(to: kerbC)
        #expect(try f.waiting.stop == kerbC)
        await gate.open()
        await f.time.settle()
        #expect(try f.state.noLiveDepartures.map(\.legId) == [fromC.id])
    }

    /// The phone sends a position every second; in traffic four of those are a few meters.
    @Test func aSlowBusWithoutLiveDataIsNoticed() async throws {
        let f = try await Fixture(routine([leg(fromB)]))
        f.platform.fix = Fix(lat: kerbB.lat, lon: kerbB.lon, accuracyMeters: 10, timeMs: f.time.nowMs, speedMps: 0)
        try await f.begin()
        f.platform.fix = nil
        for second in 1...75 {
            await f.time.advance(seconds: 1)
            f.tracker.note(Fix(
                lat: kerbB.lat + Double(second) * 7 / 111_195, lon: kerbB.lon, accuracyMeters: 8, timeMs: f.time.nowMs, speedMps: 7
            ))
        }
        await f.time.advance(seconds: 5)
        #expect(try f.riding.tripId == "trip-b-leg")
        #expect(try f.riding.scheduleOnly)
    }

    @Test func boardingUsesTheChosenCallOnALoop() async throws {
        let f = try await Fixture()
        f.planner.sequence = { _ in 42 }
        let now = f.time.now
        f.rides.journeys["trip-b-leg"] = makeJourney(
            "trip-b-leg", route: routeB,
            stops: [kerbB, end, kerbB, end].enumerated().map { (stop($1), now.addingTimeInterval(Double($0 - 2) * 600)) },
            sequences: [10, 20, 42, 50]
        )
        try await f.begin()
        await f.session.confirmBoarded("trip-b-leg")
        #expect(try f.riding.boardIndex == 2)
        #expect(f.tracker.journey?.destinationStopIndex == 3)
        #expect(f.tracker.journey?.stopsRemaining == 1)
    }

    @Test(arguments: [0, 120]) func boardingCountsFromTheDepartureAfterADwell(delay: Int) async throws {
        let onward = leg(fromC, board: end, alight: start)
        let f = try await Fixture(routine([leg(fromB, next: [onward])]))
        let departure = f.time.now.addingTimeInterval(-Double(delay))
        var journey = makeJourney("trip-b-leg", route: routeB, stops: [
            (stop(start), departure.addingTimeInterval(-1_200)), (stop(kerbB), departure.addingTimeInterval(-600)),
            (stop(end), departure.addingTimeInterval(1_200)),
        ])
        journey.stops[1].plannedDeparture = departure
        f.rides.journeys["trip-b-leg"] = journey
        try await f.begin()
        await f.session.confirmBoarded("trip-b-leg")
        await f.time.settle()

        let ride = try #require(f.tracker.journey)
        // Seven seconds pass before the rider answers.
        #expect(ride.vehicle.scheduleDeviation == delay + 7)
        let arrival = departure.addingTimeInterval(Double(delay + 7 + 1_200))
        #expect(ride.estimatedArrivalAtDestination == arrival)
        #expect(f.planner.transfers.contains { $0.stop == end && $0.at == arrival })
    }

    // MARK: Staying on past the first destination

    private func afterFirstDestination(onward: [PresetLeg] = []) async throws -> Fixture {
        let f = try await Fixture(routine([leg(fromB, alight: kerbC, next: onward), leg(fromB, id: "later")]))
        let now = f.time.now
        f.rides.journeys["trip-b-leg"] = makeJourney(
            "trip-b-leg", route: routeB,
            stops: [kerbB, kerbC, end].enumerated().map { (stop($1), now.addingTimeInterval(Double($0) * 60)) }
        )
        try await f.begin()
        await f.session.confirmBoarded("trip-b-leg")
        f.platform.fix = nil
        // At the first destination when the timetable says so.
        for _ in 0..<16 where !(f.isWaiting) {
            f.tracker.note(Fix(lat: kerbC.lat, lon: kerbC.lon, accuracyMeters: 10, timeMs: f.time.nowMs, speedMps: 0))
            await f.time.advance(seconds: 5)
        }
        #expect(try f.waiting.stop == kerbC)
        #expect(try f.waiting.stayOn?.scheduleJourney != nil)
        return f
    }

    @Test func gpsContinuesATimetableTripWithoutASecondHistoryRow() async throws {
        let f = try await afterFirstDestination()
        try await f.ride(from: kerbC, meters: [60, 100, 140, 180, 220, 260, 300, 340, 380])
        let ride = try f.riding
        #expect(ride.leg.id == "later")
        #expect(ride.boardIndex == 0)
        #expect(ride.scheduleOnly)
        #expect(f.tracker.journey?.destinationStopIndex == 2)
        #expect(try f.state.ridden.isEmpty)
        #expect(try await f.boardings.count == 1)

        f.session.confirmAlighted()
        let state = try f.state
        guard case .arrived(let stop, _) = state.phase else { Issue.record("not arrived: \(state.phase)"); return }
        #expect(stop == end)
        #expect(state.ridden.map(\.legId) == ["later"])
        #expect(state.ridden.first?.boardName == kerbB.name)
        #expect(state.ridden.first?.stopCount == 2)
        #expect(try await f.boardings.count == 1)
    }

    /// The button is pressed underground, and the trip was loaded on the way there.
    @Test func boardingNeedsNoNetwork() async throws {
        let f = try await Fixture(routine([fromB]))
        try await f.begin()
        f.rides.journeys = [:]
        #expect(await f.session.confirmBoarded("trip-b-leg"))
        guard case .riding(let ride) = try f.state.phase else { Issue.record("not riding"); return }
        #expect(ride.scheduleOnly)
        // Pressed before it left: it still leaves on time.
        #expect(try #require(f.tracker.journey).vehicle.scheduleDeviation >= 0)
    }

    @Test func boardingThatCannotBeLoadedSaysSo() async throws {
        let f = try await Fixture(routine([fromB]))
        f.rides.journeys = [:]
        try await f.begin()
        #expect(await !f.session.confirmBoarded("trip-b-leg"))
        #expect(f.isWaiting)
        // Something else may have settled it meanwhile.
        #expect(await f.session.confirmBoarded("long-gone"))
    }

    /// On a B bus that ran on to its terminus without the arrival being noticed.
    private func pastTheStop() async throws -> Fixture {
        let f = try await Fixture(routine([fromB]))
        let now = f.time.now, terminus = PresetStopRef(stopId: "terminus", name: "Terminus", lat: 47.56, lon: 19.1)
        f.rides.journeys["trip-b-leg"] = makeJourney(
            "trip-b-leg", route: routeB,
            stops: [kerbB, end, terminus].enumerated().map { (stop($1), now.addingTimeInterval(Double($0) * 60)) }
        )
        try await f.begin()
        let time = f.time
        let vehicle = { TrackedVehicle(vehicleId: "bus", tripId: "trip-b-leg", routeId: "route-b", lat: kerbB.lat, lon: kerbB.lon, lastUpdate: time.now) }
        f.rides.vehicles["trip-b-leg"] = vehicle()
        await f.session.confirmBoarded("trip-b-leg")
        #expect(try !f.riding.scheduleOnly)
        f.platform.fix = nil
        f.rides.onRefresh = { journey in
            var copy = journey
            copy.currentStopIndex = 2
            copy.vehicle.lat = terminus.lat
            copy.vehicle.lastUpdate = time.now
            return copy
        }
        await f.time.advance(seconds: 60)
        return f
    }

    /// Nobody can tell from the terminus where the rider got off.
    @Test func aMissedStopUpToTheTerminusAsksInsteadOfCountingAsArrived() async throws {
        let f = try await pastTheStop()
        #expect(try f.state.alightingUnconfirmed)
        #expect(try f.state.ridden.isEmpty)
        // It may take hours until they look at it, also on the lock screen.
        #expect(!f.platform.highRate)
        #expect(f.platform.displays.last??.detail.hasPrefix("Leszálltál?") == true)
        f.session.confirmAlighted()
        await f.time.settle()
        guard case .arrived(let stop, _) = try f.state.phase else { Issue.record("not arrived"); return }
        #expect(stop == end)
        #expect(try f.state.ridden.map(\.alightName) == ["End"])
        #expect(try !f.state.alightingUnconfirmed)
    }

    /// FUTÁR drives a bus it knows nothing of along the timetable, the real one is late: they are still on it, before their stop.
    @Test func aMadeUpVehiclePastTheStopAsksNothing() async throws {
        let f = try await Fixture(routine([fromB]))
        let now = f.time.now
        let far = (1...3).map { PresetStopRef(stopId: "far\($0)", name: "Far\($0)", lat: 47.56 + Double($0) / 100, lon: 19.1) }
        f.rides.journeys["trip-b-leg"] = makeJourney(
            "trip-b-leg", route: routeB, stops: ([kerbB, end] + far).enumerated().map { (stop($1), now.addingTimeInterval(Double($0) * 60)) }
        )
        try await f.begin()
        let time = f.time
        f.rides.vehicles["trip-b-leg"] = TrackedVehicle(
            vehicleId: "bus", tripId: "trip-b-leg", routeId: "route-b", lat: kerbB.lat, lon: kerbB.lon, lastUpdate: time.now
        )
        await f.session.confirmBoarded("trip-b-leg")
        f.platform.fix = nil
        f.rides.onRefresh = { journey in
            var copy = journey
            for index in copy.stops.indices { copy.stops[index].predictedArrival = copy.stops[index].scheduledArrival }
            copy.currentStopIndex = 2
            copy.vehicle.lat = far[0].lat
            copy.vehicle.lastUpdate = time.now
            return copy
        }
        await f.time.advance(seconds: 60)
        #expect(try !f.riding.overshot)
        #expect(try !f.state.alightingUnconfirmed)
        #expect(!f.platform.alerts.contains(.missedStop))
    }

    @Test func stillAboardAfterAMissedStopLooksOn() async throws {
        let f = try await pastTheStop()
        f.session.keepLookingAfterOvershoot()
        await f.time.settle()
        #expect(try !f.state.alightingUnconfirmed)
        #expect(try f.state.ridden.isEmpty)
        #expect(f.platform.highRate)
        guard case .locating = try f.state.phase else { Issue.record("not looking"); return }
    }

    /// Rides 400 m along with a bus the routine does not use.
    private func aboardAnother() async throws -> (Fixture, TrackedVehicle) {
        let f = try await Fixture()
        try await f.begin()
        f.platform.fix = nil
        // Away from the B and C lines, so only the bus itself can be recognised.
        let lon = 19.12
        var bus = TrackedVehicle(vehicleId: "x", tripId: "trip-x", routeId: "route-x", routeShortName: "X", lat: 0, lon: lon)
        for meters in stride(from: 0.0, through: 400, by: 40) {
            await f.time.advance(seconds: 4)
            bus.lat = kerbB.lat + meters / 111_195
            bus.lastUpdate = f.time.now
            f.rides.onboardVehicles = [bus]
            f.tracker.note(Fix(lat: bus.lat, lon: lon, accuracyMeters: 10, timeMs: f.time.nowMs, speedMps: 10))
            await f.time.settle()
        }
        return (f, bus)
    }

    @Test func anotherVehicleIsOfferedOnceAndNeverFollowedByItself() async throws {
        let (f, bus) = try await aboardAnother()
        #expect(try f.state.offRoutine?.tripId == bus.tripId)
        #expect(f.platform.alerts == [.offRoutine(route: "X", headsign: "")])
        #expect(f.tracker.journey == nil)
        f.session.ignoreOffRoutineVehicle()
        #expect(try f.state.offRoutine == nil)
        for meters in stride(from: 440.0, through: 840, by: 40) {
            await f.time.advance(seconds: 4)
            f.tracker.note(Fix(lat: kerbB.lat + meters / 111_195, lon: bus.lon, accuracyMeters: 10, timeMs: f.time.nowMs, speedMps: 10))
            await f.time.settle()
        }
        #expect(try f.state.offRoutine == nil)
        #expect(f.platform.alerts.count == 1)
    }

    @Test func followingAnotherVehicleLeavesTheRoutine() async throws {
        let (f, bus) = try await aboardAnother()
        // Without its data nothing changes, and the rider can try again.
        #expect(await f.session.followOffRoutineVehicle() == false)
        #expect(try f.state.offRoutine != nil)
        f.rides.journeys["trip-x"] = makeJourney(
            "trip-x", route: TransitRoute(id: "route-x", shortName: "X"),
            stops: [(makeStop("x1", 47.5, 19.12), f.time.now), (makeStop("x2", 47.6, 19.12), f.time.now.addingTimeInterval(900))], vehicle: bus
        )
        #expect(await f.session.followOffRoutineVehicle())
        #expect(f.session.state == nil)
        #expect(f.session.lastEnd == .handedOver)
        #expect(f.tracker.journey?.tripId == "trip-x")
        #expect(try await f.boardings.map(\.tripId) == ["trip-x"])
    }

    @Test func continuesPastAStopThatAlsoHasAnOnwardLeg() async throws {
        let f = try await afterFirstDestination(onward: [leg(fromC, id: "onward")])
        #expect(try f.waiting.legs.map(\.id) == ["onward"])
        try await f.ride(from: kerbC, meters: [60, 100, 140, 180, 220, 260, 300, 340, 380])
        #expect(try f.riding.leg.id == "later")
    }

    @Test func gettingOffAtTheFirstDestinationNeverContinuesByItself() async throws {
        let f = try await afterFirstDestination()
        f.stand(kerbC.lat, kerbC.lon)
        await f.time.advance(seconds: 190)
        let state = try f.state
        guard case .arrived(let stop, _) = state.phase else { Issue.record("not arrived: \(state.phase)"); return }
        #expect(stop == kerbC)
        #expect(state.ridden.map(\.legId) == [fromB.id])
        #expect(try await f.boardings.count == 1)
    }

    @Test func endStopClosesTheStayOnWindowWithoutAUsableFix() async throws {
        let f = try await afterFirstDestination()
        // Indoors after getting off: only vague fixes.
        f.stand(kerbC.lat, kerbC.lon, accuracy: 400)
        await f.time.advance(seconds: 190)
        guard case .arrived(let stop, _) = try f.state.phase else { Issue.record("not arrived"); return }
        #expect(stop == kerbC)
    }

    @Test func takingBackAContinuationKeepsTheFirstRideAndItsDistance() async throws {
        let f = try await afterFirstDestination()
        await f.time.settle()
        let distance = try await f.boardings.first?.distanceMeters
        #expect(distance == 111)
        try await f.ride(from: kerbC, meters: [60, 100, 140, 180, 220, 260, 300, 340, 380])
        #expect(try f.riding.leg.id == "later")
        f.session.notBoarded()
        await f.time.settle()
        #expect(try f.state.ridden.map(\.legId) == [fromB.id])
        #expect(try f.waiting.stop == kerbC)
        #expect(try await f.boardings.map(\.distanceMeters) == [distance])
    }

    @Test func takingBackAFirstRideRemovesItFromTheHistory() async throws {
        let f = try await Fixture()
        try await f.begin()
        await f.session.confirmBoarded("trip-b-leg")
        #expect(try await f.boardings.count == 1)
        f.session.notBoarded()
        await f.time.settle()
        #expect(try await f.boardings.isEmpty)
        #expect(try f.waiting.stop == kerbB)
        #expect(try f.state.noLiveDepartures.isEmpty)
    }
}
}

private extension Fixture {
    var isWaiting: Bool { if case .waiting = session.state?.phase { true } else { false } }
}
