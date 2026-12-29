import Foundation
import Observation

/// Leads the rider through a routine: notices which stop they wait at, which
/// vehicle they board, where they get off, and starts over from there until
/// the end stop. The rides themselves are followed by `RideTracker`.
@MainActor @Observable
public final class RoutineTracker {
    public private(set) var state: RoutineTrackingState?
    public private(set) var lastEnd: RoutineEnd?
    /// Rides change hands: observers must not take the gap for the end.
    public private(set) var isTransitioning = false

    public var isActive: Bool { state != nil }
    /// Not once it has arrived, when only the summary is left.
    public var isUnderway: Bool { if case .arrived = state?.phase { false } else { isActive } }

    @ObservationIgnored private let tracker: RideTracker
    @ObservationIgnored private let rides: any RideSource
    @ObservationIgnored private let planner: any RoutinePlanning
    @ObservationIgnored private let database: Database
    @ObservationIgnored private let pins: PinnedRoutineStore
    @ObservationIgnored private let planMode: @MainActor () -> RoutinePlanMode
    @ObservationIgnored public weak var platform: (any TrackingPlatform)?
    @ObservationIgnored private let clock: TrackerClock
    @ObservationIgnored private var changeListeners: [@MainActor () -> Void] = []

    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var fixes: [Fix] = []
    @ObservationIgnored private var evidence = Evidence()
    @ObservationIgnored private var ignoredTrips: Set<String> = []
    @ObservationIgnored private var recentDepartures = RecentDepartures()
    @ObservationIgnored private var lastMovingMs: Int?
    @ObservationIgnored private var phaseStartedMs = 0
    @ObservationIgnored private var rideLimitMs = 0
    @ObservationIgnored private var idleSinceMs = 0
    @ObservationIgnored private var rideStartedMs = 0
    /// Goes up with every phase; plans and lookups made for an older one are dropped.
    @ObservationIgnored private var phaseGeneration = 0
    @ObservationIgnored private var movingTicks = 0
    @ObservationIgnored private var overshootCount = 0
    @ObservationIgnored private var lastDisplay: RideDisplay?

    @ObservationIgnored private var record: RideRecord?
    @ObservationIgnored private var lastRide: OnboardJourney?
    /// An overshot ride that got lost: did they get off at their stop?
    @ObservationIgnored private var pendingAlight: (phase: RoutinePhase.Riding, journey: OnboardJourney)?
    @ObservationIgnored private var unresolvedContinuation: RoutinePhase.Riding?

    /// Departures without a live vehicle at `noLiveStopId`, by trip.
    @ObservationIgnored private var noLive: [String: BranchStep] = [:]
    @ObservationIgnored private var noLiveStopId: String?
    @ObservationIgnored private var scheduleTrips: [ScheduleTripKey: ScheduleTrip] = [:]
    @ObservationIgnored private var liveChecks: [String: (atMs: Int, live: Bool)] = [:]
    /// Where a timetable ride was assumed from, for "Nem szálltam fel".
    @ObservationIgnored private var scheduleOrigin: RoutinePhase.Waiting?
    @ObservationIgnored private var lastLiveCheckMs = 0

    private struct RideRecord { let tripId: String, rowId: Int, boardIndex: Int }
    private struct ScheduleTripKey: Hashable { let tripId: String, legId: String, sequence: Int? }

    private struct ScheduleTrip {
        let tripId: String
        let journey: OnboardJourney
        let timetable: TripTimetable
        let match: RoutineMatching.LegMatch
    }

    /// Proof gathered so far that the phone travels with a vehicle.
    private struct Evidence {
        var stayOn = CoMovement(hitsNeeded: 2, travelMeters: 100)
        var expected = CoMovement(hitsNeeded: 2, travelMeters: 100)
        var matched = CoMovement(hitsNeeded: 2, travelMeters: 50)
        var nearby = CoMovement(hitsNeeded: 2, travelMeters: 100)
        var offRoutine = CoMovement(hitsNeeded: 3, travelMeters: 250)
        var schedule = CoMovement(hitsNeeded: 2, travelMeters: 100)
        var staySchedule = CoMovement(hitsNeeded: 2, travelMeters: 100)
    }

    private static let fixWindowMs = 120_000
    private static let fixMaxAgeMs = 30_000
    private static let locateLimitMs = 25_000
    private static let locateMovingLimitMs = 2 * 60_000
    private static let movedLatelyMs = 60_000
    private static let idleLimitMs = 2 * 3_600_000
    private static let minRideLimitMs = 3 * 3_600_000
    private static let rideOverrunMs = 30 * 60_000
    private static let arrivedSummaryMs = 15 * 60_000
    private static let stayOnDecisionMs = 3 * 60_000
    private static let wanderedOffMeters = 1_500.0
    private static let kerbSwitchMarginMeters = 20.0
    private static let approachRadiusMeters = 3_000.0
    private static let crowdMeters = 80.0
    private static let scheduleDelayRange = -3 * 60...25 * 60
    private static let liveCheckTtlMs = 30_000

    public init(
        tracker: RideTracker, rides: any RideSource, planner: any RoutinePlanning, database: Database, pins: PinnedRoutineStore,
        platform: (any TrackingPlatform)? = nil, clock: TrackerClock = .system,
        planMode: @escaping @MainActor () -> RoutinePlanMode = { .standard }
    ) {
        self.tracker = tracker
        self.rides = rides
        self.planner = planner
        self.database = database
        self.pins = pins
        self.platform = platform
        self.clock = clock
        self.planMode = planMode
        tracker.onChange { [weak self] in self?.rideChanged() }
        tracker.onFix { [weak self] in self?.add($0) }
    }

    public func onChange(_ listener: @escaping @MainActor () -> Void) { changeListeners.append(listener) }
    private func changed() { for listener in changeListeners { listener() } }

    // MARK: Starting and stopping

    public func start(_ presetId: String) async throws {
        guard let saved = try await database.preset(presetId) else { throw APIError.rejected("Ez a rutin nem található.") }
        let preset = await database.placingStops(saved)
        guard preset.isComplete else { throw APIError.rejected("Ez a rutin még nincs kész.") }
        isTransitioning = true
        end(nil)
        tracker.stop()
        if pins.active?.presetId == preset.id { pins.clear() }
        lastEnd = nil
        ignoredTrips = []
        fixes = []
        idleSinceMs = clock.nowMs
        state = RoutineTrackingState(preset: preset, phase: .locating, startedAt: clock.now())
        isTransitioning = false
        enter(.locating)
        // First the lock screen: location only runs while something shows.
        show(force: true)
        platform?.setHighRateLocation(true)
        loops = [Task { [weak self] in await self?.planLoop() }, Task { [weak self] in await self?.mainLoop() }]
        changed()
    }

    public func stop() {
        guard isActive else { return }
        end(.stopped)
        tracker.stop()
    }

    /// Nobody is looking when it takes this long, so it is said outside the app.
    private func giveUp(_ reason: String) {
        stop()
        if platform?.isInForeground == false { platform?.alert(.ended(reason)) }
    }

    /// Closes the summary of a finished routine.
    public func dismissArrived() {
        if case .arrived = state?.phase { end(.arrived) }
    }

    private func end(_ reason: RoutineEnd?) {
        for loop in loops { loop.cancel() }
        loops = []
        phaseGeneration += 1
        withdrawOffRoutine()
        lastDisplay = nil
        evidence = Evidence()
        record = nil
        lastRide = nil
        pendingAlight = nil
        unresolvedContinuation = nil
        rideStartedMs = 0
        noLive = [:]
        noLiveStopId = nil
        recentDepartures.clear()
        lastMovingMs = nil
        scheduleTrips = [:]
        liveChecks = [:]
        scheduleOrigin = nil
        if state != nil, let reason { lastEnd = reason }
        state = nil
        changed()
    }

    // MARK: The rider's answers

    /// "Átváltás": leaves the routine for the vehicle they are on. False when its data did not come.
    @discardableResult
    public func followOffRoutineVehicle() async -> Bool {
        guard let vehicle = state?.offRoutine else { return true }
        let started = state?.startedAt
        let answer = await rides.ride(aboard: vehicle)
        guard let started, state?.startedAt == started else { return true }
        guard let journey = answer else { return false }
        platform?.withdrawOffRoutineAlert()
        isTransitioning = true
        end(.handedOver)
        tracker.start(journey)
        isTransitioning = false
        changed()
        await tracker.recordBoarding(journey)
        return true
    }

    public func ignoreOffRoutineVehicle() {
        guard let vehicle = state?.offRoutine else { return }
        ignoredTrips.insert(vehicle.tripId)
        withdrawOffRoutine()
    }

    public func dismissRideLost() { state?.rideLost = nil }

    /// The vehicle went quiet, and by its last times it is at the stop or past it: only the rider can tell whether they got off.
    public func mayHaveAlighted(_ now: Date) -> Bool {
        guard case .riding(let phase) = state?.phase, !phase.overshot, !phase.scheduleOnly,
              let journey = tracker.journey, journey.tripId == phase.tripId, let destination = journey.destinationStop else { return false }
        return !tracker.trustsVehicle && destination.effectiveArrival.timeIntervalSince(now) <= 120
    }

    /// "Leszálltam", on a ride that ran past its stop or has no live data.
    public func confirmAlighted() {
        if let (phase, journey) = pendingAlight {
            pendingAlight = nil
            state?.alightingUnconfirmed = false
            finishRide(phase, journey)
            return
        }
        guard case .riding(let phase) = state?.phase, phase.overshot || phase.scheduleOnly || mayHaveAlighted(clock.now()),
              let journey = tracker.journey, journey.tripId == phase.tripId else { return }
        finishRide(phase, journey)
    }

    /// "Felszálltam", on a departure without live data.
    @discardableResult
    public func confirmBoarded(_ tripId: String) async -> Bool {
        guard let state, case .waiting(let phase) = state.phase,
              let step = state.noLiveDepartures.first(where: { $0.tripId == tripId }) else { return true }
        let generation = phaseGeneration
        if let vehicle = await realVehicle(tripId) {
            guard generation == phaseGeneration else { return true }
            if await startRide(aboard: vehicle, legs: phase.legs, boardingNow: false) { return true }
        }
        let trip = await scheduleTrip(step, legs: phase.legs)
        guard generation == phaseGeneration else { return true }
        guard let trip else { return false }
        // Whoever sits in it before it leaves presses the button early. That does not make it leave any sooner.
        let delay = (clock.now().epochSeconds - trip.timetable.departure(at: trip.match.boardIndex)).atLeast(0)
        await startScheduleRide(from: phase, trip.journey, trip.timetable, trip.match, delaySeconds: delay)
        return true
    }

    /// "Nem szálltam fel": takes back a timetable ride.
    public func notBoarded() {
        guard let state, case .riding(let phase) = state.phase, phase.scheduleOnly else { return }
        ignoredTrips.insert(phase.tripId)
        let undone = phase.replacedRide == nil && record?.tripId == phase.tripId ? record : nil
        if let previous = phase.replacedRide { self.state?.ridden.append(previous) } else { record = nil }
        var origin = scheduleOrigin
            ?? RoutinePhase.Waiting(stop: phase.leg.boardStop, legs: [phase.leg], transfer: !state.ridden.isEmpty)
        origin.stayOn = nil
        leaveRide()
        // The phase first: the tracker going quiet must not read as a lost ride.
        enter(.waiting(origin))
        // Stopping would store how far the taken-back ride got. A continuation
        // shares the earlier ride's row, which already holds its distance.
        tracker.detachHistory()
        tracker.stop(keepShowing: true)
        if let undone { Task { await tracker.discardBoarding(undone.rowId) } }
        platform?.setHighRateLocation(true)
        publishNoLive()
        show(force: true)
    }

    /// "Még rajta vagyok", after an overshot ride got lost.
    public func keepLookingAfterOvershoot() {
        guard let phase = pendingAlight?.phase else { return }
        pendingAlight = nil
        unresolvedContinuation = phase
        if let previous = phase.replacedRide { state?.ridden.append(previous) }
        state?.alightingUnconfirmed = false
        enter(.locating)
        platform?.setHighRateLocation(true)
        show(force: true)
    }

    // MARK: Loops

    private func mainLoop() async {
        while !Task.isCancelled, let state {
            let wait = await tick(state)
            guard (try? await clock.sleep(wait)) != nil else { return }
        }
    }

    private func planLoop() async {
        while !Task.isCancelled, let state {
            var wait = 30_000
            if pendingAlight == nil {
                switch state.phase {
                case .riding(let phase):
                    await planAfterRide(phase)
                    wait = 60_000
                case .waiting(let phase): await plan(phase.legs)
                case .locating:
                    await plan(state.preset.legs)
                    wait = 45_000
                case .approaching(let phase):
                    await plan(phase.legs.isEmpty ? state.preset.legs : phase.legs)
                    wait = 45_000
                case .arrived: wait = 60_000
                }
                show()
            }
            guard (try? await clock.sleep(wait)) != nil else { return }
        }
    }

    /// One look at the situation; how long until the next.
    private func tick(_ state: RoutineTrackingState) async -> Int {
        switch state.phase {
        case .riding(let phase):
            // A ride whose feed went quiet at the destination never confirms
            // arrival; it must not keep GPS running for the rest of the day.
            if phaseAgeMs > rideLimitMs {
                giveUp("Régóta nincs hír erről az útról, ezért a rutin leállt.")
                return 60_000
            }
            if pendingAlight != nil { return 10_000 }
            return phase.scheduleOnly ? await scheduleRideTick(phase) : 30_000
        case .arrived:
            if phaseAgeMs > Self.arrivedSummaryMs { end(.arrived) }
            return 60_000
        default:
            if clock.nowMs - idleSinceMs > Self.idleLimitMs {
                giveUp("Két órája nem volt felszállás, ezért a rutin leállt.")
                return 60_000
            }
            if pendingAlight != nil { return 10_000 }
        }
        switch state.phase {
        case .locating: return await locate(state)
        case .approaching: return await approach(state)
        case .waiting(let phase): return await waitForBoarding(phase)
        default: return 30_000
        }
    }

    // MARK: Finding the rider

    private func locate(_ state: RoutineTrackingState) async -> Int {
        guard let fix = await freshFix() else { return 5_000 }
        // A short trace first, so standing and riding can be told apart.
        if phaseAgeMs < 6_000, fixes.count < 3 { return 3_000 }
        let moving = noteMoving()
        let all = RoutineMatching.allLegs(state.preset)
        if !moving {
            if let (stop, legs) = RoutineMatching.legsBoardingNear(all, lat: fix.lat, lon: fix.lon) {
                enterWaiting(stop, legs)
                return 3_000
            }
        } else if await detectRide(fix, legs: all, boardingNow: false) {
            return 10_000
        }
        // Someone riding a bus is not on the way to a stop, so wait longer for proof.
        guard phaseAgeMs > Self.locateLimitMs, !movedLately || phaseAgeMs > Self.locateMovingLimitMs else { return 4_000 }
        // The nearest stop of the routine, not always its first: someone at a
        // transfer stop joins the routine there.
        let near = RoutineMatching.legsBoardingNear(all, lat: fix.lat, lon: fix.lon, radiusMeters: Self.approachRadiusMeters)
        let legs = near?.legs ?? state.preset.legs
        enter(.approaching(.init(
            stops: near.map { [$0.stop] } ?? state.preset.legs.map(\.boardStop).distinct { $0.stopId }, legs: legs
        )))
        // The plan so far starts at the routine's first stop.
        if legs.map(\.id) != state.preset.legs.map(\.id) {
            self.state?.evaluation = nil
            Task { await plan(legs) }
        }
        platform?.setHighRateLocation(movedLately)
        show(force: true)
        return 4_000
    }

    private func approach(_ state: RoutineTrackingState) async -> Int {
        guard let fix = await freshFix() else { return 15_000 }
        let all = RoutineMatching.allLegs(state.preset)
        let moving = noteMoving()
        platform?.setHighRateLocation(movedLately)
        if let (stop, legs) = RoutineMatching.legsBoardingNear(all, lat: fix.lat, lon: fix.lon) {
            enterWaiting(stop, legs)
            return 3_000
        }
        if moving { return await detectRide(fix, legs: all, boardingNow: false) ? 10_000 : 5_000 }
        return movedLately ? 5_000 : 15_000
    }

    private func enterWaiting(_ stop: PresetStopRef, _ legs: [PresetLeg]) {
        guard pendingAlight == nil, let preset = state?.preset else { return }
        let choices = legs.flatMap { [$0] + RoutineMatching.siblings(preset, of: $0) }.distinct(by: \.id)
        let isStart = preset.legs.contains { $0.boardStop.stopId == stop.stopId }
        enter(.waiting(.init(stop: stop, legs: legs, transfer: !isStart, choices: choices)))
        // Whatever was asked about on the way is moot at a routine stop.
        withdrawOffRoutine()
        Task {
            await plan(legs)
            show(force: true)
        }
    }

    // MARK: Waiting

    private func waitForBoarding(_ initial: RoutinePhase.Waiting) async -> Int {
        // At an end stop only staying on could continue the routine. Indoors
        // after getting off is when GPS gives out, so the window closes anyway.
        let isOver = initial.legs.isEmpty && phaseAgeMs > Self.stayOnDecisionMs
        let generation = phaseGeneration, found = await freshFix()
        // Another routine may have started meanwhile.
        guard generation == phaseGeneration else { return 1_000 }
        guard let fix = found else {
            if isOver { arrive(initial.stop) }
            return isOver ? 60_000 : 8_000
        }
        let now = clock.now()
        let moving = noteMoving()
        // Only someone on foot changes kerbs: a bus pulling away from one kerb
        // past another is a ride from the first.
        let phase = moving ? initial : kerb(at: fix, initial)
        if phase != initial {
            enter(.waiting(phase))
            state?.evaluation = nil
            Task {
                await plan(phase.legs)
                show(force: true)
            }
        }
        guard let state else { return 8_000 }
        movingTicks = moving ? movingTicks + 1 : 0
        publishNoLive()
        // The plan drops a bus once its time is up, but a late one is still
        // pulling in, and that is the one they get on.
        let expected = recentDepartures.watch(
            stopId: phase.stop.stopId, steps: state.nextDepartures(Set(phase.legs.map(\.id))), now: now, ignored: ignoredTrips
        )
        let departureNear = expected.contains {
            (-180...480).contains($0.departure.epochSeconds - now.epochSeconds) || $0.boardableWithoutLive(now: now)
        }
        let leftStop = BoardingDetector.leftStop(fix, phase.stop)
        platform?.setHighRateLocation(departureNear || moving || leftStop || phase.stayOn != nil)

        // 1) Did not get off after all: still on the vehicle just left.
        if moving, let stay = phase.stayOn {
            let generation = phaseGeneration
            let vehicle = try? await rides.vehicle(tripId: stay.tripId)
            guard generation == phaseGeneration else { return 4_000 }
            if let match = BoardingDetector.coMovingVehicle(
                fix, moving: true, stop: phase.stop, vehicles: [vehicle].compactMap { $0 }, now: now
            ), evidence.stayOn.hit(match.tripId, fix),
               await startRide(aboard: match, legs: stay.legs, boardingNow: false, continuing: true, boardIndex: stay.boardIndex) {
                return 10_000
            }
            guard generation == phaseGeneration else { return 4_000 }
            if await continueScheduleRide(phase, fix) { return 10_000 }
        }
        if phase.legs.isEmpty {
            if phaseAgeMs > Self.stayOnDecisionMs {
                arrive(phase.stop)
                return 60_000
            }
            return moving ? 4_000 : 6_000
        }
        if moving {
            // 2) One of the vehicles the plan expects from here.
            let near = expected.filter { abs($0.departure.epochSeconds - now.epochSeconds) <= 15 * 60 }.distinct(by: \.tripId).prefix(4)
            let vehicles = await concurrentMap(Array(near)) { [rides] step in try? await rides.vehicle(tripId: step.tripId) }.compactMap(\.self)
            if let match = BoardingDetector.coMovingVehicle(fix, moving: true, stop: phase.stop, vehicles: vehicles, now: now) {
                if evidence.expected.hit(match.tripId, fix),
                   await startRide(aboard: match, legs: phase.legs, boardingNow: true) { return 10_000 }
            } else {
                evidence.expected.reset()
            }
            // 3) Whatever the onboard matcher sees, on routine lines only. Every
            // kerb of the transfer counts: the one believed may be wrong.
            if movingTicks >= 3 || leftStop,
               await detectRide(fix, legs: (phase.legs + phase.choices).distinct(by: \.id), boardingNow: false) { return 10_000 }
            // 4) A trip without live data whose line the phone travels along.
            if await detectScheduleRide(phase, fix) { return 10_000 }
            return 4_000
        }
        // Walked away without a ride: start over.
        if phase.stop.hasCoordinates, fix.distance(to: phase.stop) > Self.wanderedOffMeters {
            enter(.locating)
            platform?.setHighRateLocation(true)
            show(force: true)
            return 3_000
        }
        return departureNear ? 6_000 : 15_000
    }

    /// The wait at the kerb the rider walked to, if they clearly did.
    private func kerb(at fix: Fix, _ phase: RoutinePhase.Waiting) -> RoutinePhase.Waiting {
        guard let (stop, legs) = RoutineMatching.legsBoardingNear(phase.choices, lat: fix.lat, lon: fix.lon) else { return phase }
        let current = phase.stop
        let same = StopMatching.isSameStopId(stop.stopId, current.stopId) || (stop.lat == current.lat && stop.lon == current.lon)
        let boardsHere = phase.choices.contains { StopMatching.isSameStopId($0.boardStop.stopId, current.stopId) }
        if !same, boardsHere, current.hasCoordinates,
           fix.distance(to: current) - fix.distance(to: stop) < Self.kerbSwitchMarginMeters { return phase }
        var copy = phase
        copy.stop = stop
        copy.legs = legs
        return copy
    }

    // MARK: Noticing a ride

    private func detectRide(_ fix: Fix, legs: [PresetLeg], boardingNow: Bool) async -> Bool {
        let samples = fixes.spaced(limit: 20).map {
            OnboardPositionSample(
                lat: $0.lat, lon: $0.lon, timestamp: $0.timeMs / 1000, accuracyMeters: $0.accuracyMeters, speedMetersPerSecond: $0.speedMps
            )
        }
        let generation = phaseGeneration
        let onboard = (try? await rides.onboard(samples)) ?? []
        let seen = onboard.isEmpty ? (try? await rides.vehicles(near: GeoPt(lat: fix.lat, lon: fix.lon), radius: 150)) ?? [] : onboard
        let vehicles = seen.filter { !$0.tripId.isEmpty && !ignoredTrips.contains($0.tripId) }
        guard generation == phaseGeneration, !vehicles.isEmpty else { return false }
        let now = clock.now()
        // One candidate at a time, and only once the rider has travelled with
        // it: a bus pulling in next to someone at the stop is close too.
        let fromMatcher = !onboard.isEmpty
        let evidencePath: WritableKeyPath<Evidence, CoMovement> = fromMatcher ? \.matched : \.nearby
        if fromMatcher { evidence.nearby.reset() } else { evidence.matched.reset() }
        let onRoutine = vehicles.filter { vehicle in
            legs.contains { RoutineMatching.routeAllowed($0, routeId: vehicle.routeId, shortName: vehicle.routeShortName) }
        }
        if let best = BoardingDetector.rideCandidate(onRoutine, fix: fix, bearing: bearing, now: now, fromMatcher: fromMatcher) {
            if evidence[keyPath: evidencePath].hit(best.tripId, fix),
               await startRide(aboard: best, legs: legs, boardingNow: boardingNow) { return true }
        } else {
            evidence[keyPath: evidencePath].reset()
        }
        if generation == phaseGeneration { considerOffRoutine(fix, vehicles, now) }
        return false
    }

    /// Asks, once sure, whether to follow a vehicle that is not the routine's.
    private func considerOffRoutine(_ fix: Fix, _ vehicles: [TrackedVehicle], _ now: Date) {
        guard let state, state.offRoutine == nil else { return }
        let accuracy = fix.accuracyMeters ?? 30
        let foreign = vehicles.filter { !RoutineMatching.usesRoute(state.preset, routeId: $0.routeId, shortName: $0.routeShortName) }
        let candidate = VehicleMatching.decide(
            VehicleMatching.rank(
                foreign, lat: fix.lat, lon: fix.lon, accuracyMeters: accuracy, bearing: bearing, now: now,
                maxAgeSeconds: 180, maxDistanceMeters: 100
            ),
            accuracyMeters: accuracy, maxAutoSelectAccuracyMeters: 25
        ).autoSelected
        // In a crowd of buses the nearest one proves nothing.
        let crowded = vehicles.count { $0.distance(fromLat: fix.lat, lon: fix.lon) <= Self.crowdMeters } > 1
        guard let candidate, !crowded else {
            evidence.offRoutine.reset()
            return
        }
        guard evidence.offRoutine.hit(candidate.tripId, fix) else { return }
        self.state?.offRoutine = candidate
        platform?.alert(.offRoutine(route: candidate.routeShortName, headsign: candidate.headsign))
    }

    private func withdrawOffRoutine() {
        guard state?.offRoutine != nil else { return }
        platform?.withdrawOffRoutineAlert()
        state?.offRoutine = nil
    }

    private func startRide(
        aboard vehicle: TrackedVehicle, legs: [PresetLeg], boardingNow: Bool, continuing: Bool = false, boardIndex: Int = -1
    ) async -> Bool {
        guard pendingAlight == nil else { return false }
        let generation = phaseGeneration
        guard let journey = await rides.ride(aboard: vehicle), generation == phaseGeneration, let state,
              let match = RoutineMatching.matchLeg(
                  legs, routeId: journey.route.id, shortName: journey.route.shortName.ifBlank(vehicle.routeShortName),
                  tripStops: journey.stops.map(\.stop), currentIndex: journey.currentStopIndex, boardingNow: boardingNow
              ) else { return false }
        let resumed = unresolvedContinuation.flatMap { $0.tripId == journey.tripId ? $0 : nil }
        let sameRide = continuing || resumed != nil
        let previousRecord = sameRide && record?.tripId == journey.tripId ? record : nil
        let board = sameRide
            ? (boardIndex >= 0 ? boardIndex : resumed?.boardIndex ?? previousRecord?.boardIndex ?? match.boardIndex)
            : match.boardIndex
        let ride = journey.settingDestination(match.alightIndex)
        await begin(
            ride,
            phase: .init(
                leg: match.leg, tripId: journey.tripId, vehicleId: vehicle.vehicleId, boardIndex: board,
                replacedRide: continuing || resumed?.replacedRide != nil ? state.ridden.last : nil
            ),
            previousRecord: previousRecord, origin: nil
        ) { tracker.start(ride, inRoutine: true) }
        return true
    }

    private func begin(
        _ journey: OnboardJourney, phase: RoutinePhase.Riding, previousRecord: RideRecord?, origin: RoutinePhase.Waiting?,
        startTracker: () -> Void
    ) async {
        pendingAlight = nil
        unresolvedContinuation = nil
        lastRide = journey
        enter(.riding(phase))
        let nowMs = clock.nowMs
        // Fixed at boarding, so a stale feed cannot keep extending it.
        let remainingMs = ((journey.destinationStop?.effectiveArrival.epochMs ?? 0) - nowMs).atLeast(0)
        rideLimitMs = max(Self.minRideLimitMs, remainingMs + Self.rideOverrunMs)
        scheduleOrigin = origin
        overshootCount = 0
        rideStartedMs = nowMs
        lastLiveCheckMs = nowMs
        withdrawOffRoutine()
        if phase.replacedRide != nil, state?.ridden.isEmpty == false { state?.ridden.removeLast() }
        state?.rideLost = nil
        state?.alightingUnconfirmed = false
        platform?.setHighRateLocation(false)
        startTracker()
        // The tracker starts at the vehicle's current stop. A ride is noticed
        // only after a while, so the leg's own board stop is handed over.
        if let previousRecord {
            tracker.attachHistory(previousRecord.rowId, boardIndex: phase.boardIndex)
        } else {
            record = nil
            let generation = phaseGeneration
            if let id = await tracker.recordBoarding(journey, boardIndex: phase.boardIndex), generation == phaseGeneration {
                record = RideRecord(tripId: journey.tripId, rowId: id, boardIndex: phase.boardIndex)
            }
        }
        Task { if case .riding(let current) = state?.phase { await planAfterRide(current) } }
        changed()
    }

    // MARK: Rides without live data

    private func detectScheduleRide(_ phase: RoutinePhase.Waiting, _ fix: Fix) async -> Bool {
        let legIds = Set(phase.legs.map(\.id)), now = clock.now()
        let candidates = (state?.noLiveDepartures ?? [])
            .filter { legIds.contains($0.legId) && !ignoredTrips.contains($0.tripId) && $0.boardableWithoutLive(now: now) }
            .prefix(3)
        guard !candidates.isEmpty, BoardingDetector.leftStop(fix, phase.stop) else {
            evidence.schedule.reset()
            return false
        }
        let trace = fixes, generation = phaseGeneration
        var best: (trip: ScheduleTrip, delay: Int)?
        for step in candidates {
            if await hasLiveVehicle(step.tripId) { continue }
            guard let trip = await scheduleTrip(step, legs: phase.legs),
                  let meters = ScheduleBoarding.riddenMeters(trip.timetable, boardIndex: trip.match.boardIndex, fixes: trace)
            else { continue }
            let delay = (Double(now.epochSeconds) - trip.timetable.dueTime(at: meters)).roundedInt
            guard Self.scheduleDelayRange.contains(delay) else { continue }
            if best.map({ abs(delay) < abs($0.delay) }) ?? true { best = (trip, delay) }
        }
        guard generation == phaseGeneration else { return false }
        guard let best else {
            evidence.schedule.reset()
            return false
        }
        guard evidence.schedule.hit(best.trip.tripId, fix) else { return false }
        return await startScheduleRide(from: phase, best.trip.journey, best.trip.timetable, best.trip.match, delaySeconds: best.delay)
    }

    @discardableResult
    private func startScheduleRide(
        from phase: RoutinePhase.Waiting, _ base: OnboardJourney, _ timetable: TripTimetable,
        _ match: RoutineMatching.LegMatch, delaySeconds: Int, continuing: Bool = false
    ) async -> Bool {
        guard pendingAlight == nil, let state, state.phase == .waiting(phase) else { return false }
        var estimator = ScheduleRideEstimator(
            timetable: timetable, boardIndex: match.boardIndex, alightIndex: match.alightIndex, initialDelaySeconds: delaySeconds
        )
        // Someone who changes needs the next departures soon.
        estimator.graceSeconds = match.leg.next.isEmpty ? 180 : 60
        var boarded = base
        boarded.currentStopIndex = match.boardIndex
        let journey = estimator.apply(to: boarded.settingDestination(match.alightIndex), nowMs: clock.nowMs)
        await begin(
            journey,
            phase: .init(
                leg: match.leg, tripId: journey.tripId, vehicleId: journey.vehicle.vehicleId, boardIndex: match.boardIndex,
                replacedRide: continuing ? state.ridden.last : nil, scheduleOnly: true
            ),
            previousRecord: continuing && record?.tripId == journey.tripId ? record : nil, origin: phase
        ) { tracker.startSchedule(journey, estimator: estimator) }
        return true
    }

    /// Stayed on a timetable ride past the stop: on to the later one.
    private func continueScheduleRide(_ phase: RoutinePhase.Waiting, _ fix: Fix) async -> Bool {
        guard let stay = phase.stayOn, let journey = stay.scheduleJourney, let previous = journey.destinationStopIndex,
              let timetable = TripTimetable.create(stops: journey.stops, shape: journey.encodedPolyline.map(Polyline.decode))
        else { return false }
        let nowMs = clock.nowMs
        let trace = fixes.filter { (0...Self.fixMaxAgeMs).contains(nowMs - $0.timeMs) }
        guard ScheduleBoarding.riddenMeters(timetable, boardIndex: previous, fixes: trace) != nil else {
            evidence.staySchedule.reset()
            return false
        }
        guard let match = RoutineMatching.spanOnTrip(
            stay.legs, routeId: journey.route.id, shortName: journey.route.shortName,
            tripStops: journey.stops.map(\.stop), boardIndex: stay.boardIndex
        ), match.alightIndex > previous, evidence.staySchedule.hit(stay.tripId, fix) else { return false }
        return await startScheduleRide(
            from: phase, journey, timetable, match, delaySeconds: journey.vehicle.scheduleDeviation, continuing: true
        )
    }

    /// Looks for the vehicle of a timetable ride; it may start reporting late.
    private func scheduleRideTick(_ phase: RoutinePhase.Riding) async -> Int {
        guard let journey = tracker.journey, journey.tripId == phase.tripId else { return 15_000 }
        if journey.stopsRemaining <= 2 { platform?.setHighRateLocation(true) }
        let nowMs = clock.nowMs
        guard nowMs - lastLiveCheckMs >= RideTracker.liveCheckMs else { return 15_000 }
        lastLiveCheckMs = nowMs
        guard let vehicle = await rides.freshVehicle(tripId: phase.tripId, now: clock.now()) else { return 15_000 }
        if let fix = fixes.last, nowMs - fix.timeMs <= Self.fixMaxAgeMs, BoardingDetector.usable(fix),
           vehicle.distance(fromLat: fix.lat, lon: fix.lon) > RideTracker.liveMeters { return 15_000 }
        guard let destination = journey.destinationStopIndex, let live = await rides.ride(aboard: vehicle),
              live.currentStopIndex < destination, !live.isMadeUp(before: false),
              // The ride may have ended while the requests ran.
              case .riding(var current) = state?.phase, current.tripId == phase.tripId, current.scheduleOnly else { return 15_000 }
        current.vehicleId = vehicle.vehicleId
        current.scheduleOnly = false
        state?.phase = .riding(current)
        scheduleOrigin = nil
        let ride = live.settingDestination(destination)
        lastRide = ride
        tracker.detachHistory()
        tracker.start(ride, inRoutine: true)
        if let record, record.tripId == phase.tripId { tracker.attachHistory(record.rowId, boardIndex: phase.boardIndex) }
        platform?.setHighRateLocation(false)
        changed()
        return 30_000
    }

    /// The trip's fresh vehicle, unless FUTÁR only makes it up.
    private func realVehicle(_ tripId: String) async -> TrackedVehicle? {
        guard let vehicle = await rides.freshVehicle(tripId: tripId, now: clock.now()) else { return nil }
        return await rides.ride(aboard: vehicle)?.isMadeUp(before: false) == true ? nil : vehicle
    }

    private func hasLiveVehicle(_ tripId: String) async -> Bool {
        if let known = liveChecks[tripId], clock.nowMs - known.atMs < Self.liveCheckTtlMs { return known.live }
        let started = state?.startedAt, nowMs = clock.nowMs
        let live = await realVehicle(tripId) != nil
        if state?.startedAt == started { liveChecks[tripId] = (nowMs, live) }
        return live
    }

    private func scheduleTrip(_ step: BranchStep, legs: [PresetLeg]) async -> ScheduleTrip? {
        let key = ScheduleTripKey(tripId: step.tripId, legId: step.legId, sequence: step.boardStopSequence)
        if let known = scheduleTrips[key] { return known }
        guard let journey = try? await rides.journey(
            tripId: step.tripId, vehicleId: "", requireVehicle: false, previous: nil, departure: step.departure
        ) else { return nil }
        let own = legs.filter { $0.id == step.legId }
        guard let match = RoutineMatching.spanOnTrip(
            own.isEmpty ? legs : own, routeId: journey.route.id, shortName: journey.route.shortName.ifBlank(step.routeShortName),
            tripStops: journey.stops.map(\.stop),
            boardIndex: step.boardStopSequence.flatMap { sequence in journey.stops.firstIndex { $0.sequence == sequence } }
        ), let timetable = TripTimetable.create(stops: journey.stops, shape: journey.encodedPolyline.map(Polyline.decode))
        else { return nil }
        let trip = ScheduleTrip(tripId: step.tripId, journey: journey, timetable: timetable, match: match)
        scheduleTrips[key] = trip
        return trip
    }

    /// Keeps departures nobody has a live vehicle for, even once their time is up.
    private func rememberNoLive(_ phase: RoutinePhase.Waiting, _ result: PresetEvaluation) async {
        let generation = phaseGeneration, now = clock.now()
        let legIds = Set(phase.legs.map(\.id))
        let planned = result.nextDepartures.isEmpty ? result.branches.compactMap(\.steps.first) : result.nextDepartures
        let steps = recentDepartures.watch(stopId: phase.stop.stopId, steps: planned, now: now, ignored: ignoredTrips)
            .filter { legIds.contains($0.legId) }
        var fallback: [(String, BranchStep?)] = []
        for step in steps {
            var timetable = step
            timetable.live = false
            // A predicted time does not mean there is a vehicle to follow.
            var needed = !step.live
            if !needed, timetable.boardableWithoutLive(now: now) { needed = await !hasLiveVehicle(step.tripId) }
            fallback.append((step.tripId, needed ? timetable : nil))
        }
        // The lookups may finish after they moved on.
        guard generation == phaseGeneration else { return }
        if noLiveStopId != phase.stop.stopId {
            noLive = [:]
            noLiveStopId = phase.stop.stopId
        }
        for (tripId, step) in fallback { noLive[tripId] = step }
        publishNoLive()
        // Loaded in time: "Felszálltam" is pressed underground, where there may be no network.
        let soon = noLive.values.filter { $0.departure.timeIntervalSince(now) <= 20 * 60 }.sorted { $0.departure < $1.departure }
        for step in soon.prefix(4) where generation == phaseGeneration { _ = await scheduleTrip(step, legs: phase.legs) }
    }

    private func publishNoLive() {
        let now = clock.now().epochSeconds
        noLive = noLive.filter { now - $0.value.departure.epochSeconds <= BranchStep.noLiveGraceSeconds && !ignoredTrips.contains($0.key) }
        let list = noLive.values.stableSorted { a, b in
            a.departure == b.departure ? a.tripId < b.tripId : a.departure < b.departure
        }
        if state != nil, state?.noLiveDepartures != list { state?.noLiveDepartures = list }
    }

    // MARK: Rides ending

    private func rideChanged() {
        guard state != nil, !isTransitioning else { return }
        if let message = tracker.error {
            state?.rideLost = message
            tracker.clearError()
        }
        guard case .riding(var phase) = state?.phase else { return }
        if let arrived = tracker.arrived, arrived.tripId == phase.tripId {
            // Past the planned stop, all the way to the terminus: only the rider knows where they got off.
            if phase.overshot {
                loseRide(phase)
                return tracker.stop(keepShowing: true)
            }
            lastRide = arrived
            return finishRide(phase, arrived)
        }
        guard let journey = tracker.journey else { return loseRide(phase) }
        guard journey.tripId == phase.tripId else { return }
        lastRide = journey
        defer { changed() }
        // A timetable ride never runs past its destination.
        guard !phase.scheduleOnly, let destination = journey.destinationStopIndex else { return }
        // The feed can jump past the stop before the arrival is confirmed.
        // A vehicle that is only made up, or silent, says nothing new about that.
        if journey.currentStopIndex <= destination { overshootCount = 0 } else if tracker.trustsVehicle { overshootCount += 1 }
        if phase.overshot != (overshootCount > 0) {
            phase.overshot = overshootCount > 0
            state?.phase = .riding(phase)
        }
        guard overshootCount >= 2 else { return }
        let stop = journey.destinationStop?.stop
        let target = stop.map { PresetStopRef(stopId: $0.id, name: $0.name, lat: $0.lat, lon: $0.lon) }
            .flatMap { $0.hasCoordinates ? $0 : nil } ?? phase.leg.alightStop
        if BoardingDetector.separatedAtDestination(
            fixes, stop: target, vehicle: journey.vehicle, rideStartedMs: rideStartedMs, now: clock.now()
        ) { finishRide(phase, journey) }
    }

    /// The tracker gave up on the ride: find out again where the rider is.
    private func loseRide(_ phase: RoutinePhase.Riding) {
        if phase.overshot, let lastRide, lastRide.tripId == phase.tripId {
            pendingAlight = (phase, lastRide)
            state?.alightingUnconfirmed = true
            state?.evaluation = nil
        } else if let previous = phase.replacedRide {
            state?.ridden.append(previous)
        }
        leaveRide()
        enter(.locating)
        // Location first: a lost ride took the lock screen down with it.
        show(force: true)
        // Until they say whether they got off, nothing is looked for.
        platform?.setHighRateLocation(pendingAlight == nil)
    }

    private func finishRide(_ phase: RoutinePhase.Riding, _ journey: OnboardJourney) {
        guard let preset = state?.preset else { return }
        tracker.settleStopAlerts()
        let destination = (journey.destinationStopIndex ?? journey.stops.lastIndex).atLeast(0)
        // Where the leg boards, not where the ride was first noticed.
        let board = (phase.boardIndex >= 0 ? phase.boardIndex : tracker.boardIndex).clamped(to: 0...journey.stops.lastIndex.atLeast(0))
        let from = journey.stops[safe: board], to = journey.stops[safe: destination]
        state?.ridden.append(RiddenLeg(
            legId: phase.leg.id, route: journey.route, headsign: journey.vehicle.headsign,
            boardName: from?.stop.name ?? phase.leg.boardStop.name, alightName: to?.stop.name ?? phase.leg.alightStop.name,
            departure: from?.effectiveDeparture, arrival: to?.effectiveArrival,
            stopCount: destination > board ? destination - board : nil
        ))
        let stayLegs = RoutineMatching.stayOnOptions(
            preset, leg: phase.leg, routeId: journey.route.id, shortName: journey.route.shortName,
            tripStops: journey.stops.map(\.stop), alightIndex: destination
        ).map(\.leg)
        leaveRide()
        if phase.leg.next.isEmpty, stayLegs.isEmpty { return arrive(phase.leg.alightStop) }
        enter(.waiting(.init(
            stop: phase.leg.alightStop, legs: phase.leg.next, transfer: true,
            stayOn: stayLegs.isEmpty ? nil : StayOn(
                tripId: phase.tripId, vehicleId: phase.vehicleId, legs: stayLegs, boardIndex: board,
                scheduleJourney: phase.scheduleOnly ? journey : nil
            )
        )))
        tracker.stop(keepShowing: true)
        platform?.setHighRateLocation(true)
        show(force: true)
        if !phase.leg.next.isEmpty { Task { await plan(phase.leg.next) } }
    }

    private func leaveRide() {
        idleSinceMs = clock.nowMs
        fixes = []
        evidence = Evidence()
        rideStartedMs = 0
        scheduleOrigin = nil
    }

    private func arrive(_ stop: PresetStopRef) {
        enter(.arrived(stop: stop, at: clock.now()))
        state?.evaluation = nil
        tracker.rest()
        changed()
    }

    // MARK: Planning

    private func plan(_ legs: [PresetLeg], incoming: TransferArrival? = nil) async {
        guard let state else { return }
        guard let first = legs.first else {
            if state.evaluation != nil { self.state?.evaluation = nil }
            return
        }
        let generation = phaseGeneration, now = clock.now()
        var transfer = incoming
        if transfer == nil, case .waiting(let phase) = state.phase { transfer = TransferArrival(stop: phase.stop, at: now) }
        let onward = CommutePreset(id: state.preset.id, name: state.preset.name, startStop: first.boardStop, legs: legs)
        let result = await planner.plan(onward, now: now, mode: planMode(), incoming: transfer)
        // Made for a phase that has since ended: it would put the finished leg
        // back in front.
        guard generation == phaseGeneration, let latest = self.state else { return }
        // A failed lookup keeps the previous plan.
        if !(result.dataUnavailable && result.branches.isEmpty && latest.evaluation != nil) { self.state?.evaluation = result }
        if case .waiting(let phase) = latest.phase { await rememberNoLive(phase, result) }
        changed()
    }

    private func planAfterRide(_ phase: RoutinePhase.Riding) async {
        let arrival = tracker.journey?.destinationStop?.effectiveArrival ?? clock.now()
        await plan(phase.leg.next, incoming: TransferArrival(stop: phase.leg.alightStop, at: arrival))
    }

    // MARK: Positions

    private func add(_ fix: Fix) {
        guard state != nil, fixes.last?.timeMs != fix.timeMs else { return }
        fixes.append(fix)
        fixes.removeAll { fix.timeMs - $0.timeMs > Self.fixWindowMs }
    }

    private func freshFix() async -> Fix? {
        if let latest = fixes.last, clock.nowMs - latest.timeMs <= Self.fixMaxAgeMs, BoardingDetector.usable(latest) {
            setNoLocation(false)
            return latest
        }
        let generation = phaseGeneration
        let fix = await platform?.currentFix()
        guard generation == phaseGeneration else { return nil }
        if let fix { add(fix) }
        let usable = BoardingDetector.usable(fix)
        setNoLocation(!usable)
        return usable ? fix : nil
    }

    private func setNoLocation(_ missing: Bool) {
        if state != nil, state?.noLocation != missing { state?.noLocation = missing }
    }

    private var bearing: Double? {
        let recent = fixes.suffix(6)
        guard recent.count >= 2, let a = recent.first, let b = recent.last,
              distanceMeters(a.lat, a.lon, b.lat, b.lon) >= 12 else { return nil }
        return bearingDegrees(a.lat, a.lon, b.lat, b.lon)
    }

    private func noteMoving() -> Bool {
        let moving = BoardingDetector.isMoving(fixes)
        if moving { lastMovingMs = clock.nowMs }
        return moving
    }

    private var movedLately: Bool { lastMovingMs.map { clock.nowMs - $0 < Self.movedLatelyMs } ?? false }

    // MARK: Phases

    private var phaseAgeMs: Int { clock.nowMs - phaseStartedMs }

    private func enter(_ phase: RoutinePhase) {
        phaseStartedMs = clock.nowMs
        phaseGeneration += 1
        movingTicks = 0
        evidence = Evidence()
        // Late trips belong to the stop they were seen at; a timetable ride
        // keeps them for "Nem szálltam fel".
        let keepsNoLive = switch phase {
        case .waiting(let waiting): waiting.stop.stopId == noLiveStopId
        case .riding(let riding): riding.scheduleOnly
        default: false
        }
        if !keepsNoLive {
            noLive = [:]
            noLiveStopId = nil
            state?.noLiveDepartures = []
        }
        state?.phase = phase
        changed()
    }

    // MARK: Lock screen

    /// The routine's own state outside the app; rides show themselves.
    public func show(force: Bool = false) {
        guard let display = state?.display(now: clock.now(), ignoring: ignoredTrips), force || display != lastDisplay else { return }
        lastDisplay = display
        platform?.show(display)
    }
}

extension BranchStep {
    public var badge: RideDisplay.Badge { .init(routeShortName, color: routeColor) }
}

extension RoutineTrackingState {
    /// What to show outside the app between two rides, nil while riding.
    public func display(now: Date, ignoring ignored: Set<String> = []) -> RideDisplay? {
        func departures(_ steps: some Sequence<BranchStep>) -> [RideDisplay.Departure] {
            // The next one of each line: a second 7E would hide the 7 leaving first.
            steps.distinct(by: \.routeShortName).prefix(2).map {
                .init(badge: $0.badge, time: $0.departure, live: $0.live, isLate: !$0.live && $0.departure < now)
            }
        }
        switch phase {
        case .riding, .arrived: return nil
        case .locating:
            return RideDisplay(title: preset.name, detail: alightingUnconfirmed ? "Leszálltál? Koppints ide, és erősítsd meg." : rideLost == nil ? "Helyzet meghatározása" : "Megszakadt a járat követése, helyzet meghatározása")
        case .approaching(let approaching):
            let next = evaluation?.best?.steps.first
            return RideDisplay(
                title: preset.name, detail: next?.boardStop.name ?? "Menj ide: \(approaching.stops.first?.name ?? "")",
                departures: departures([next].compactMap { $0 })
            )
        case .waiting(let waiting) where waiting.isEnd: return RideDisplay(title: waiting.stop.name, detail: "Megérkeztél")
        case .waiting(let waiting):
            let legIds = Set(waiting.legs.map(\.id))
            let next = departures(nextDepartures(legIds).filter { $0.departure > now.addingTimeInterval(-90) || !$0.live })
            return RideDisplay(
                title: waiting.stop.name,
                detail: next.isEmpty ? "Várakozás a járatra" : waiting.transfer ? "Átszállás" : preset.name,
                departures: next,
                boarding: manualBoardingCandidates(legIds, now: now).first { !ignored.contains($0.tripId) }
                    .map { .init(route: $0.routeShortName, tripId: $0.tripId) }
            )
        }
    }
}
