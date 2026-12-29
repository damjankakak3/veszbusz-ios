import Foundation
import Observation

/// Follows one ride: refreshes it, notices the arrival and warns before the
/// destination. A running routine hands its rides to the same tracker.
@MainActor @Observable
public final class RideTracker {
    public private(set) var journey: OnboardJourney?
    /// The last request failed: what is shown is older than it looks.
    public private(set) var isStale = false
    /// The ride as it ended at its destination.
    public private(set) var arrived: OnboardJourney?
    /// Why following stopped by itself, until seen.
    public private(set) var error: String?
    public private(set) var startedAt: Date?
    public private(set) var latestFix: Fix?
    /// Where the rider got on, on the trip.
    public private(set) var boardIndex = 0

    public var isActive: Bool { journey != nil && arrived == nil }

    @ObservationIgnored private let rides: any RideSource
    @ObservationIgnored private let database: Database
    @ObservationIgnored public weak var platform: (any TrackingPlatform)?
    @ObservationIgnored private let clock: TrackerClock
    /// Called after every change of the ride and after every position.
    @ObservationIgnored private var changeListeners: [@MainActor () -> Void] = []
    @ObservationIgnored private var fixListeners: [@MainActor (Fix) -> Void] = []

    @ObservationIgnored private var loop: Task<Void, Never>?
    /// One refresh at a time.
    @ObservationIgnored private let exclusive = Exclusive()
    /// Goes up with every start and stop; answers for an older one are dropped.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var inRoutine = false
    @ObservationIgnored private var estimator: ScheduleRideEstimator?
    /// When the rider was told that the stop is coming.
    @ObservationIgnored private var warnedMs: Int?
    @ObservationIgnored private var warnedLast = false
    /// When iOS says it by itself, should the app not be there any more, or know nothing new.
    @ObservationIgnored private var planned: Date?
    /// FUTÁR only makes this vehicle up, on time where the timetable says.
    @ObservationIgnored private var isMadeUp = false
    /// The timetable ride is over by the clock alone: nobody knows whether they are off.
    @ObservationIgnored private var endedByClock = false
    @ObservationIgnored private var overstay: Overstay?
    /// When the vehicle itself last said it reaches the terminus. The timetable knows nothing of a delay.
    @ObservationIgnored private var lastLiveEnd: Date?
    @ObservationIgnored private var warnedMissed = false
    @ObservationIgnored private var arrivalHits = 0
    @ObservationIgnored private var polls = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lastStopIndex = -1
    @ObservationIgnored private var steadyPolls = 0
    @ObservationIgnored private var startedMs = 0
    @ObservationIgnored private var lastPollMs = 0
    @ObservationIgnored private var maxDurationMs = TrackingRelevance.baseMaxTrackingMs

    @ObservationIgnored private var historyId: Int?
    @ObservationIgnored private var furthestIndex = 0

    // A phone that slept through half the ride must not report an arrival the
    // rider was not there for.
    @ObservationIgnored private var backgroundedMs: Int?
    @ObservationIgnored private var needsValidation = false
    @ObservationIgnored private var lastRelevantMs = 0
    /// The phone has been seen at the vehicle. Whoever follows it from afar has nothing to get off from.
    @ObservationIgnored private var wasAboard = false
    /// Where the phone was in the last two minutes.
    @ObservationIgnored private var trace: [Fix] = []

    private static let refreshMs = 7_000
    private static let scheduleTickMs = 5_000
    private static let maxFailures = 6
    private static let arrivalConfirmations = 2
    private static let fullRefreshEvery = 5
    private static let warnStops = 2
    private static let warnSeconds = 6 * 60.0
    private static let warnMeters = 300.0
    /// The last word, and only when the first one is some time ago.
    private static let lastWarnSeconds = 45.0
    private static let lastWarnMeters = 250.0
    private static let lastWarnAfterMs = 60_000
    private static let plannedSeconds = 2 * 60.0
    /// So close to its time the vehicle is not just passing by.
    private static let loopSeconds = 2 * 60.0
    /// The phone alone has no stops to count by, so it speaks up a little earlier.
    private static let phoneWarnMeters = 500.0
    /// On a fast train 500 meters are over before anyone has stood up.
    private static let phoneWarnSeconds = 90.0
    /// The phone stands at the stop.
    private static let atStopMeters = 80.0
    private static let goneSeconds = 180.0
    /// Older word of the vehicle is good for a warning, but at the stop the phone knows better.
    private static let freshWordSeconds = 60
    /// So much closer to the stretch after a stop than to the one before it, the phone is past that stop.
    private static let pastStopMeters = 25.0
    public static let liveCheckMs = 60_000
    public static let liveMeters = 500.0
    /// Nobody walks this far in this time: they are still on board.
    private static let overstayMs = 150_000
    private static let overstayMeters = 350.0

    /// A ride that has just ended at its stop.
    private struct Overstay {
        let tripId: String
        let stop: TransitStop
        let sinceMs: Int
        var askedMs = 0
        /// Only this keeps the phone's position coming.
        var isAlone = false
    }

    public init(rides: any RideSource, database: Database, platform: (any TrackingPlatform)? = nil, clock: TrackerClock = .system) {
        self.rides = rides
        self.database = database
        self.platform = platform
        self.clock = clock
    }

    public func onChange(_ listener: @escaping @MainActor () -> Void) { changeListeners.append(listener) }
    public func onFix(_ listener: @escaping @MainActor (Fix) -> Void) { fixListeners.append(listener) }
    private func changed() { for listener in changeListeners { listener() } }

    // MARK: Starting and stopping

    public func start(_ journey: OnboardJourney, inRoutine: Bool = false) {
        begin(journey, inRoutine: inRoutine)
        let session = session
        loop = Task { [weak self] in
            while let self, self.isCurrent(session), !self.outlived() {
                guard (try? await self.clock.sleep(self.pollIntervalMs)) != nil else { return }
                await self.exclusive.run { await self.poll(session) }
            }
        }
        changed()
    }

    /// A ride without live data: the timetable, corrected by the phone.
    /// `takeOverLive` switches to the vehicle once it shows up.
    public func startSchedule(_ journey: OnboardJourney, estimator: ScheduleRideEstimator, inRoutine: Bool = true, takeOverLive: Bool = false) {
        begin(journey, inRoutine: inRoutine)
        self.estimator = estimator
        let session = session
        loop = Task { [weak self] in
            var lastLiveCheckMs = self?.clock.nowMs ?? 0
            while let self, self.isCurrent(session), !self.outlived() {
                await self.exclusive.run { if self.isCurrent(session) { self.scheduleTick() } }
                if takeOverLive, self.isCurrent(session), self.clock.nowMs - lastLiveCheckMs >= Self.liveCheckMs {
                    lastLiveCheckMs = self.clock.nowMs
                    if await self.switchToLive(session) { return }
                }
                guard (try? await self.clock.sleep(Self.scheduleTickMs)) != nil else { return }
            }
        }
        changed()
    }

    private func begin(_ journey: OnboardJourney, inRoutine: Bool) {
        // The same ride going on with live data has been warned about already.
        let goesOn = self.journey?.tripId == journey.tripId && self.journey?.destinationStopIndex == journey.destinationStopIndex
        let warned = goesOn ? warnedMs : nil, last = goesOn && warnedLast, aboard = goesOn && wasAboard
        storeDistance()
        reset()
        self.inRoutine = inRoutine
        self.journey = journey
        warnedMs = warned
        warnedLast = last
        wasAboard = aboard
        if warned == nil { platform?.withdrawStopAlerts() }
        noteVehicle(journey)
        startedAt = clock.now()
        startedMs = clock.nowMs
        lastPollMs = startedMs
        lastRelevantMs = startedMs
        boardIndex = journey.currentStopIndex
        furthestIndex = journey.currentStopIndex
        maxDurationMs = TrackingRelevance.maxTrackingMs(journey, now: clock.now())
        show()
        planWarning()
    }

    /// `keepShowing`: a routine goes on and shows its own state next.
    public func stop(keepShowing: Bool = false) {
        let over = keepShowing ? overstay : nil
        storeDistance()
        reset()
        startedAt = nil
        overstay = over
        if !keepShowing {
            platform?.show(nil)
            platform?.setHighRateLocation(false)
        }
        changed()
    }

    /// Arrived, and nothing comes after this ride.
    public func rest() {
        let over = overstay
        storeDistance()
        reset()
        startedAt = nil
        overstay = over
        windDown()
        changed()
    }

    /// The phone's position stays on for a moment longer: whoever slept through the stop rides on.
    private func windDown() {
        platform?.setHighRateLocation(false)
        guard let over = overstay, clock.nowMs - over.sinceMs < Self.overstayMs else {
            overstay = nil
            platform?.show(nil)
            return
        }
        overstay?.isAlone = true
        var display = RideDisplay(title: over.stop.name, detail: "Megérkeztél")
        display.isOver = true
        platform?.show(display)
        let session = session
        loop = Task { [weak self] in
            guard let self, (try? await self.clock.sleep(Self.overstayMs)) != nil, session == self.session else { return }
            self.endOverstay()
        }
    }

    private func endOverstay() {
        let wasAlone = overstay?.isAlone == true
        overstay = nil
        if wasAlone { platform?.show(nil) }
    }

    /// The phone goes on past the stop together with the vehicle.
    private func noticeOverstay(_ fix: Fix) {
        guard let over = overstay else { return }
        let nowMs = clock.nowMs
        guard nowMs - over.sinceMs <= Self.overstayMs else { return endOverstay() }
        guard nowMs - over.askedMs >= 10_000, (fix.accuracyMeters ?? .infinity) <= 50,
              distanceMeters(fix.lat, fix.lon, over.stop.lat, over.stop.lon) >= Self.overstayMeters else { return }
        overstay?.askedMs = nowMs
        Task {
            guard let vehicle = await rides.freshVehicle(tripId: over.tripId, now: clock.now()), overstay?.sinceMs == over.sinceMs,
                  vehicle.distance(fromLat: fix.lat, lon: fix.lon) <= Self.warnMeters else { return }
            platform?.alert(.missedStop)
            endOverstay()
        }
    }

    private func forgetWarnings() {
        warnedMs = nil
        warnedLast = false
        warnedMissed = false
        arrivalHits = 0
        dropPlan()
    }

    private func reset() {
        session += 1
        loop?.cancel()
        loop = nil
        estimator = nil
        journey = nil
        arrived = nil
        lastLiveEnd = nil
        isMadeUp = false
        endedByClock = false
        overstay = nil
        error = nil
        latestFix = nil
        trace = []
        forgetWarnings()
        polls = 0
        failures = 0
        lastStopIndex = -1
        steadyPolls = 0
        backgroundedMs = nil
        needsValidation = false
        wasAboard = false
    }

    private func expire(_ message: String? = nil) {
        let inRoutine = inRoutine
        storeDistance()
        reset()
        startedAt = nil
        error = message
        if !inRoutine {
            platform?.show(nil)
            // In the app it is there to read.
            if let message, platform?.isInForeground == false { platform?.alert(.ended(message)) }
        }
        changed()
    }

    public func clearError() { error = nil }

    /// A single ride has a hard cap; a routine watches over its own rides.
    private func outlived() -> Bool {
        guard !inRoutine, clock.nowMs - startedMs > maxDurationMs else { return false }
        expire("A követés leállt, mert a járat már rég odaért volna.")
        return true
    }

    private func isCurrent(_ session: Int) -> Bool { session == self.session && isActive }

    // MARK: Live rides

    private var pollIntervalMs: Int {
        if let journey, let destination = journey.destinationStopIndex,
           (1...2).contains(destination - journey.currentStopIndex) { return 5_000 }
        return steadyPolls >= 3 ? 15_000 : Self.refreshMs
    }

    private func poll(_ session: Int) async {
        guard isCurrent(session) else { return }
        // Coming back to the app may not have settled it: a weak fix, a tunnel.
        if needsValidation, await dropIfElsewhere(session, asking: false) { return }
        guard isCurrent(session), let current = journey else { return }
        polls += 1
        do {
            let fresh = polls % Self.fullRefreshEvery == 0
                ? try await rides.journey(
                    tripId: current.tripId, vehicleId: current.vehicle.vehicleId, requireVehicle: false, previous: current,
                    departure: nil
                )
                : try await rides.refresh(current)
            lastPollMs = clock.nowMs
            guard isCurrent(session) else { return }
            failures = 0
            apply(fresh)
            steadyPolls = fresh.currentStopIndex == lastStopIndex ? steadyPolls + 1 : 0
            lastStopIndex = fresh.currentStopIndex
            await settle(session)
        } catch {
            lastPollMs = clock.nowMs
            guard isCurrent(session) else { return }
            show(stale: true)
            warnByPhone()
            if await confirmArrival(session) { return }
            guard isCurrent(session) else { return }
            // A tunnel or a server in trouble says nothing about the ride, and requests fail
            // routinely in the background. Only an answer that knows nothing of the trip counts.
            guard platform?.isInForeground ?? true, !Self.isOutage(error) else { return }
            failures += 1
            if failures >= Self.maxFailures {
                expire("A BKK már nem küld adatot erről a járatról. Ha még tart az út, keresd meg újra.")
            }
        }
    }

    private static func isOutage(_ error: any Error) -> Bool {
        if case APIError.http(let status) = error { return status >= 500 || status == 429 }
        return error is URLError
    }

    /// Takes over fresh data without losing a destination picked meanwhile.
    private func apply(_ fresh: OnboardJourney) {
        isStale = false
        noteVehicle(fresh)
        guard let latest = journey else { return }
        var destination = latest.destinationStopIndex
        if let index = destination, let target = latest.stops[safe: index] {
            destination = fresh.stops.firstIndex { $0.sequence == target.sequence && $0.stop.id == target.stop.id } ?? index
        }
        journey = destination == nil ? fresh : fresh.settingDestination(destination)
        furthestIndex = max(furthestIndex, fresh.currentStopIndex)
        // A train that gets later needs more time than it did at the start.
        if let end = fresh.stops.last?.effectiveArrival {
            let needed = end.epochMs - startedMs + TrackingRelevance.tripEndSlackMs
            maxDurationMs = max(maxDurationMs, min(needed, TrackingRelevance.absoluteMaxTrackingMs))
        }
    }

    /// What a refresh leads to: arrival, warnings, the lock screen.
    private func settle(_ session: Int) async {
        noteAboard()
        if await confirmArrival(session) { return }
        guard isCurrent(session) else { return }
        if await gotOffUnnoticed(session) { return }
        guard isCurrent(session) else { return }
        show()
        warnMissedStop()
        warn()
        changed()
    }

    public func setDestination(_ index: Int) {
        guard let journey, index > journey.currentStopIndex, journey.stops.indices.contains(index),
              journey.stops[index].dropOffAllowed != false else { return }
        forgetWarnings()
        platform?.withdrawStopAlerts()
        estimator?.retarget(index)
        self.journey = journey.settingDestination(index)
        show()
        planWarning()
        changed()
    }

    /// Back to riding without a stop picked.
    public func clearDestination() {
        // A ride by the timetable always goes to its own stop.
        guard let journey, journey.destinationStopIndex != nil, estimator == nil else { return }
        forgetWarnings()
        platform?.withdrawStopAlerts()
        self.journey = journey.settingDestination(nil)
        show()
        changed()
    }

    /// Brings the ride up to date now: coming back to the app, pull to refresh.
    public func refreshNow() async {
        let session = session
        await exclusive.run { [self] in
            guard isCurrent(session), let current = journey else { return }
            if estimator != nil { return scheduleTick() }
            if needsValidation, await dropIfElsewhere(session, asking: true) { return }
            guard isCurrent(session) else { return }
            do {
                let fresh = try await rides.refresh(current)
                lastPollMs = clock.nowMs
                guard isCurrent(session) else { return }
                // Old data after a long time in the background: is the rider still aboard?
                if fresh.vehicle.stale, needsValidation, await hasLeft() {
                    if isCurrent(session) { expire(Self.leftMessage) }
                    return
                }
                guard isCurrent(session) else { return }
                apply(fresh)
                await settle(session)
            } catch {
                guard isCurrent(session) else { return }
                show(stale: true)
                warnByPhone()
                if await confirmArrival(session) { return }
                guard isCurrent(session) else { return }
                if needsValidation, await hasLeft(), isCurrent(session) { expire(Self.leftMessage) }
            }
        }
    }

    // MARK: Timetable rides

    private func scheduleTick() {
        guard let current = journey, var estimator else { return }
        let nowMs = clock.nowMs
        if let latestFix { _ = estimator.offer(latestFix) }
        lastPollMs = nowMs
        let updated = estimator.apply(to: current, nowMs: nowMs)
        journey = updated
        furthestIndex = max(furthestIndex, updated.currentStopIndex)
        let alight = updated.stops[safe: estimator.alightIndex].map { GeoPt(lat: $0.stop.lat, lon: $0.stop.lon) }
            .flatMap { isValidCoordinate($0.lat, $0.lon) ? $0 : nil }
        arrivalHits = estimator.reachedAlight(fix: latestFix, alight: alight, nowMs: nowMs) ? arrivalHits + 1 : 0
        self.estimator = estimator
        if arrivalHits >= Self.arrivalConfirmations {
            endedByClock = latestFix.map { nowMs - $0.timeMs > 30_000 } ?? true
            return arrive(updated)
        }
        show()
        warn()
        changed()
    }

    private func switchToLive(_ session: Int) async -> Bool {
        guard let fix = latestFix, let estimator, let tripId = journey?.tripId,
              // FUTÁR's on-time stand-in for a trip without data is not live data.
              let vehicle = await rides.freshVehicle(tripId: tripId, now: clock.now()),
              vehicle.distance(fromLat: fix.lat, lon: fix.lon) <= Self.liveMeters,
              TimetableRideMatcher.liveMatches(estimator.timetable, riderDelaySeconds: estimator.delaySeconds, vehicle: vehicle),
              let live = await rides.ride(aboard: vehicle),
              isCurrent(session), let current = journey else { return false }
        let destination = current.destinationStopIndex.flatMap { $0 > live.currentStopIndex ? $0 : nil }
        let row = historyId, board = boardIndex, routine = inRoutine
        historyId = nil
        start(live.settingDestination(destination), inRoutine: routine)
        if let row { attachHistory(row, boardIndex: board) }
        return true
    }

    // MARK: Arrival

    /// `isOff`: the phone has shown already that they are not on board any more.
    private func arrive(_ journey: OnboardJourney, isOff: Bool = false) {
        let destination = journey.goalIndex
        var journey = journey
        // The phone may get there before the estimate does.
        journey.currentStopIndex = destination
        journey.vehicle.approachesStop = false
        journey = journey.settingDestination(destination)
        furthestIndex = max(furthestIndex, destination)
        storeDistance()
        loop?.cancel()
        dropPlan()
        self.journey = journey
        arrived = journey
        // At the terminus everybody has to get off.
        if !isOff, destination < journey.stops.lastIndex, let stop = journey.stops[safe: destination]?.stop {
            overstay = Overstay(tripId: journey.tripId, stop: stop, sinceMs: clock.nowMs)
        }
        if !inRoutine { windDown() }
        changed()
    }

    private func confirmArrival(_ session: Int) async -> Bool {
        guard let candidate = journey, !candidate.stops.isEmpty, isThere(candidate) else {
            arrivalHits = 0
            return false
        }
        if needsValidation {
            let hasLeft = await hasLeft()
            guard isCurrent(session), journey == candidate else { return true }
            // Underground nobody can tell. The vehicle is there either way.
            if hasLeft {
                expire(Self.leftMessage)
                return true
            }
        }
        arrivalHits += 1
        guard arrivalHits >= Self.arrivalConfirmations else { return false }
        var there = candidate
        // A vehicle that cannot be believed may be reported further on. One that can has taken them along to the terminus.
        if isPhoneThere(candidate) || !trusts(candidate), let destination = there.destinationStopIndex { there.currentStopIndex = min(there.currentStopIndex, destination) }
        arrive(there)
        return true
    }

    /// The vehicle is past the destination, but the rider is not on it: they got off as planned while nobody could tell.
    /// A routine looks after this itself.
    private func gotOffUnnoticed(_ session: Int) async -> Bool {
        guard !inRoutine, !warnedMissed, let journey, let destination = journey.destinationStopIndex,
              journey.currentStopIndex > destination, canWarn else { return false }
        if !hasSeparated(journey) {
            guard await relevance(asking: true) == .irrelevant else { return false }
            guard isCurrent(session), self.journey == journey else { return true }
        }
        var there = journey
        there.currentStopIndex = destination
        furthestIndex = destination
        arrive(there, isOff: true)
        return true
    }

    /// The phone stayed at the stop, the vehicle did not.
    private func hasSeparated(_ journey: OnboardJourney) -> Bool {
        guard let stop = journey.destinationStop?.stop else { return false }
        let place = PresetStopRef(stopId: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon)
        return BoardingDetector.separatedAtDestination(trace, stop: place, vehicle: journey.vehicle, rideStartedMs: startedMs, now: clock.now())
    }

    private func noteVehicle(_ journey: OnboardJourney) {
        if !journey.vehicle.stale { lastLiveEnd = journey.stops.last?.effectiveArrival }
        isMadeUp = journey.isMadeUp(before: isMadeUp)
    }

    /// Whether the feed's word on where the vehicle is can be believed.
    public var trustsVehicle: Bool { journey.map(trusts) ?? false }

    private func trusts(_ journey: OnboardJourney) -> Bool {
        !isMadeUp && TrackingRelevance.isVehicleTrustworthy(journey.vehicle, now: clock.now())
    }

    private func isThere(_ journey: OnboardJourney) -> Bool {
        let goal = journey.goalIndex, last = journey.stops.lastIndex
        let due = max(journey.stops[last].effectiveArrival, lastLiveEnd ?? .distantPast)
        if trusts(journey) && journey.currentStopIndex == goal || isPhoneThere(journey) { return true }
        // At the terminus the feed often drops the vehicle before it arrives there.
        return goal == last && journey.vehicle.stale && journey.currentStopIndex >= last - 1
            && clock.now().timeIntervalSince(due) > Self.goneSeconds
    }

    private func hasFreshWord(_ journey: OnboardJourney) -> Bool {
        !isStale && trusts(journey) && journey.vehicle.hasFreshPosition(now: clock.now(), maxAgeSeconds: Self.freshWordSeconds)
    }

    /// Without fresh word from the vehicle the phone tells that this is the stop.
    private func isPhoneThere(_ journey: OnboardJourney) -> Bool {
        guard !hasFreshWord(journey), let destination = journey.destinationStop else { return false }
        return isPhoneNear(destination, of: journey, within: Self.atStopMeters)
    }

    // MARK: Is the rider still aboard?

    public func enteredBackground() { if isActive { backgroundedMs = clock.nowMs } }

    public func enteredForeground() {
        if let since = backgroundedMs, clock.nowMs - since >= TrackingRelevance.foregroundValidationAfterMs { needsValidation = true }
        backgroundedMs = nil
    }

    private func markRelevant() {
        needsValidation = false
        lastRelevantMs = clock.nowMs
    }

    /// Not knowing ends nothing: a metro has no position for half an hour, and
    /// a forgotten ride has its own time limit.
    private func dropIfElsewhere(_ session: Int, asking: Bool) async -> Bool {
        let decision = await relevance(asking: asking)
        guard isCurrent(session) else { return true }
        switch decision {
        case .relevant: markRelevant()
        case .irrelevant:
            if wasAboard {
                expire(Self.leftMessage)
                return true
            }
            // As far from it as ever.
            needsValidation = false
        case .unknown: break
        }
        return false
    }

    /// They were on it, and now they are far from all of it.
    private func hasLeft() async -> Bool { await relevance(asking: true) == .irrelevant && wasAboard }

    /// Never without a word: whoever opens the app for the ride would find nothing.
    private static let leftMessage = "A követés leállt, mert a telefon már messze van a járattól."

    private func noteAboard() {
        guard !wasAboard, let vehicle = journey?.vehicle, let fix = latestFix, clock.nowMs - fix.timeMs <= 30_000,
              (fix.accuracyMeters ?? .infinity) <= TrackingRelevance.maxAccuracyMeters, vehicle.hasValidLocation,
              vehicle.hasFreshPosition(now: clock.now(), maxAgeSeconds: TrackingRelevance.maxVehicleAgeSeconds) else { return }
        wasAboard = vehicle.distance(fromLat: fix.lat, lon: fix.lon) <= TrackingRelevance.nearVehicleMeters
    }

    /// `asking` turns the location on for a moment when the last position is old.
    private func relevance(asking: Bool) async -> TrackingRelevance.Decision {
        guard let journey else { return .unknown }
        if clock.nowMs - lastRelevantMs < TrackingRelevance.cacheMs { return .relevant }
        var fix = latestFix
        if asking, fix.map({ clock.nowMs - $0.timeMs > 30_000 }) ?? true { fix = await platform?.currentFix() }
        return TrackingRelevance.evaluate(
            journey,
            user: fix.map { .init(lat: $0.lat, lon: $0.lon, accuracyMeters: $0.accuracyMeters, timestampMs: $0.timeMs) },
            now: clock.now()
        )
    }

    // MARK: Location

    /// Every position while something is followed. Also the background
    /// heartbeat: iOS may hold timers back, but it wakes the app for these.
    public func note(_ fix: Fix) {
        latestFix = fix
        trace = trace.filter { fix.timeMs - $0.timeMs <= 120_000 } + [fix]
        for listener in fixListeners { listener(fix) }
        warnByPhone()
        warnLast()
        noticeOverstay(fix)
        if isActive, clock.nowMs - lastPollMs >= 30_000 {
            lastPollMs = clock.nowMs
            Task { await refreshNow() }
        }
    }

    // MARK: Lock screen and warnings

    private func show(stale: Bool = false) {
        isStale = stale
        guard let journey, let display = RideDisplay(journey, boardIndex: boardIndex, stale: stale) else { return }
        platform?.show(display)
    }

    private var canWarn: Bool {
        guard let journey else { return false }
        // The estimate comes from the rider's own phone: there is no feed to distrust.
        return journey.scheduleOnly || trusts(journey)
    }

    /// Everything there is to say about the stop, after news of the ride.
    private func warn() {
        noteSpoken()
        warnApproaching()
        // The feed is up to three minutes behind, and by then the phone may be at the stop already.
        warnByPhone()
        warnLast()
        warnAtStop()
        planWarning()
    }

    /// What iOS has said by itself counts as said.
    private func noteSpoken() {
        guard let time = planned, time <= clock.now() else { return }
        planned = nil
        if warnedMs == nil { warnedMs = time.epochMs }
    }

    /// Leaves word with iOS for the moment the stop should be near. While all goes well it is put off or taken back in time.
    private func planWarning() {
        guard warnedMs == nil, arrived == nil, let journey, let destination = journey.destinationStop, journey.stopsRemaining > 0 else {
            return dropPlan()
        }
        let now = clock.now(), arrival = destination.effectiveArrival
        // So late it has been left there before.
        guard arrival.timeIntervalSince(now) > 40 else { return }
        // Once it is due it stays where it is, or every look would put it off until the stop is there.
        let soonest = min(planned ?? .distantFuture, now.addingTimeInterval(30))
        let time = max(arrival.addingTimeInterval(-Self.plannedSeconds), soonest)
        guard planned.map({ abs($0.timeIntervalSince(time)) >= 10 }) ?? true else { return }
        planned = time
        platform?.planAlert(.approaching(route: journey.route.shortName, stopsRemaining: nil, destination: destination.stop.name), at: time)
    }

    private func dropPlan() {
        guard planned != nil else { return }
        planned = nil
        platform?.dropPlannedAlert()
    }

    /// The first word from the vehicle after a while, and it stands at the stop already.
    private func warnAtStop() {
        guard warnedMs == nil, arrived == nil, let journey, let destination = journey.destinationStop, journey.stopsRemaining == 0,
              canWarn else { return }
        warnedMs = clock.nowMs
        warnedLast = true
        platform?.alert(.getOffHere(route: journey.route.shortName, destination: destination.stop.name))
    }

    /// They are off, and what was said about the stop is over. Not if it was said just now, or if only the clock says that they are off.
    func settleStopAlerts() {
        guard !endedByClock, warnedMs.map({ clock.nowMs - $0 >= 30_000 }) ?? true else { return }
        platform?.withdrawStopAlerts()
    }

    private func warnMissedStop() {
        guard !warnedMissed, arrived == nil, let journey, let destination = journey.destinationStopIndex,
              journey.currentStopIndex > destination, canWarn, !hasSeparated(journey) else { return }
        warnedMissed = true
        // "Mindjárt leszállsz" is over.
        platform?.withdrawStopAlerts()
        platform?.alert(.missedStop)
    }

    private func warnApproaching() {
        guard warnedMs == nil, let journey, let destination = journey.destinationStop, canWarn else { return }
        let stop = destination.stop
        let remaining = journey.stopsRemaining
        guard remaining > 0 else { return }
        let vehicle = journey.vehicle, left = destination.effectiveArrival.timeIntervalSince(clock.now())
        // Two stops of a train can be twenty minutes away. And a line may pass near the stop on a loop, long before it calls there.
        guard (remaining <= Self.warnStops && left <= Self.warnSeconds)
            || ((remaining <= Self.warnStops + 1 || left <= Self.loopSeconds)
                && vehicle.hasValidLocation && vehicle.distance(fromLat: stop.lat, lon: stop.lon) <= Self.warnMeters) else { return }
        warnedMs = clock.nowMs
        dropPlan()
        platform?.alert(.approaching(route: journey.route.shortName, stopsRemaining: remaining, destination: stop.name))
    }

    /// The phone's own position tells that the stop is near, whatever the vehicle says or does not say.
    /// How many stops are left it cannot tell.
    private func warnByPhone() {
        noteSpoken()
        guard warnedMs == nil, arrived == nil, let journey, let destination = journey.destinationStop,
              // A vehicle that cannot be believed may be reported there already.
              journey.stopsRemaining > 0 || !canWarn,
              isPhoneNear(destination, of: journey, within: max(Self.phoneWarnMeters, (latestFix?.speedMps ?? 0) * Self.phoneWarnSeconds))
        else { return }
        warnedMs = clock.nowMs
        dropPlan()
        platform?.alert(.approaching(route: journey.route.shortName, stopsRemaining: nil, destination: destination.stop.name))
    }

    /// The stop is next and close, as the vehicle or the phone says.
    private func warnLast() {
        guard let warnedMs, !warnedLast, clock.nowMs - warnedMs >= Self.lastWarnAfterMs, arrived == nil,
              let journey, let destination = journey.destinationStop else { return }
        let stop = destination.stop, vehicle = journey.vehicle, knows = canWarn
        guard journey.stopsRemaining > 0 || !knows else { return }
        let isSoon = destination.effectiveArrival.timeIntervalSince(clock.now()) <= Self.lastWarnSeconds
        let isNext = knows && !journey.scheduleOnly && journey.stopsRemaining == 1
            && (isSoon || (vehicle.hasValidLocation && vehicle.distance(fromLat: stop.lat, lon: stop.lon) <= Self.lastWarnMeters))
        // The feed is some way behind the phone, so there may be one stop more by its count.
        let mayBeNext = !knows || isStale || journey.scheduleOnly || journey.stopsRemaining <= 2
        if isNext || (mayBeNext && isPhoneNear(destination, of: journey, within: Self.lastWarnMeters) && isPhoneOnLastStretch(journey)) {
            warnedLast = true
            platform?.alert(.getOff(route: journey.route.shortName, destination: stop.name))
        } else if journey.scheduleOnly, journey.stopsRemaining == 1, isSoon, !knowsPlace {
            // Underground the clock alone counts the stops. Half a minute late, and "the next one" would be one too early.
            warnedLast = true
            platform?.alert(.approaching(route: journey.route.shortName, stopsRemaining: nil, destination: stop.name))
        }
    }

    private var knowsPlace: Bool {
        latestFix.map { clock.nowMs - $0.timeMs <= 30_000 && ($0.accuracyMeters ?? .infinity) <= 150 } ?? false
    }

    /// Past the stop before the destination, as the line runs. As the crow flies there may be another stop in between.
    private func isPhoneOnLastStretch(_ journey: OnboardJourney) -> Bool {
        guard let fix = latestFix, let index = journey.destinationStopIndex, index > 0,
              let route = RouteGeometry.build(stops: journey.stops, shape: Polyline.decode(journey.encodedPolyline)) else { return false }
        let place = GeoPt(lat: fix.lat, lon: fix.lon), meters = route.stopMeters
        let before = route.line.offset(of: place, from: meters[max(0, index - 2)], to: meters[index - 1])
        let after = route.line.offset(of: place, from: meters[index - 1], to: meters[index])
        return before - after >= max(Self.pastStopMeters, (fix.accuracyMeters ?? 0) / 2)
    }

    private func isPhoneNear(_ destination: JourneyStop, of journey: OnboardJourney, within meters: Double) -> Bool {
        let left = destination.effectiveArrival.timeIntervalSince(clock.now())
        // At the last moment a poor position is better than none.
        let vagueness = left <= Self.loopSeconds && meters > Self.atStopMeters ? 150.0 : 50
        guard let fix = latestFix, clock.nowMs - fix.timeMs <= 30_000, (fix.accuracyMeters ?? .infinity) <= vagueness else { return false }
        func distance(_ stop: JourneyStop) -> Double { distanceMeters(fix.lat, fix.lon, stop.stop.lat, stop.stop.lon) }
        let near = distance(destination)
        guard left <= 2 * Self.warnSeconds, near <= meters else { return false }
        // On a loop the line passes near it earlier too, and then a stop from much sooner is about as close.
        let from = journey.currentStopIndex, to = (journey.destinationStopIndex ?? journey.goalIndex) - Self.warnStops
        let earlier = journey.stops[from..<max(from, to)]
        return left <= Self.loopSeconds || !earlier.contains { distance($0) <= near + 100 }
    }

    // MARK: History

    /// Stores the boarding and keeps its row for the distance; the row's id.
    @discardableResult
    public func recordBoarding(_ journey: OnboardJourney, boardIndex: Int? = nil) async -> Int? {
        guard let first = journey.stops.first?.stop, !first.id.isEmpty, !first.name.isBlank else { return nil }
        let vehicleId = journey.vehicle.vehicleId
        let row = TripHistoryRow(
            type: TripEvent.boarded.rawValue, routeId: journey.route.id, routeShortName: journey.route.shortName,
            headsign: journey.vehicle.headsign, stopId: first.id,
            stopName: first.name, tripId: journey.tripId, timestamp: clock.nowMs,
            vehicleId: storedVehicleId(vehicleId),
            vehicleLabel: isStableVehicleId(vehicleId) ? journey.vehicle.licensePlate?.nonBlank.map(leadVehicleUnit) : nil
        )
        guard let id = try? await database.addHistory(row) else { return nil }
        if self.journey?.tripId == journey.tripId { attachHistory(id, boardIndex: boardIndex) }
        return id
    }

    public func attachHistory(_ id: Int, boardIndex: Int? = nil) {
        historyId = id
        if let boardIndex {
            self.boardIndex = boardIndex
            show()
        }
    }

    public func detachHistory() { historyId = nil }

    public func discardBoarding(_ id: Int) async { _ = try? await database.removeUnsyncedHistory(id) }

    private func storeDistance() {
        guard let id = historyId, let journey else { return }
        historyId = nil
        let (from, to, database) = (boardIndex, furthestIndex, database)
        Task.detached {
            guard let meters = riddenMeters(journey.stops, from: from, to: to, shape: journey.encodedPolyline) else { return }
            try? await database.setDistance(id, meters: meters)
        }
    }
}
