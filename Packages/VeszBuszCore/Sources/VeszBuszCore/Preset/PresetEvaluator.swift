import Foundation

/// One stop of a trip: when this vehicle gets there and when it leaves.
public struct TripStopTime: Hashable, Sendable {
    var stopId: String
    var stopSequence: Int
    var scheduled: Date
    var predicted: Date?
    var scheduledDeparture: Date? = nil
    var predictedDeparture: Date? = nil
    /// False where one can only get on.
    var dropOffAllowed: Bool? = nil
    var name: String = ""
    var lat: Double = 0
    var lon: Double = 0

    /// What matters when getting off.
    var effective: Date { predicted ?? scheduled }
    /// What matters when getting on.
    var effectiveDeparture: Date { predictedDeparture ?? scheduledDeparture ?? effective }
}

/// Everything the evaluator needs from the network.
public protocol PresetDataSource: Sendable {
    /// Departures in the next `minutesAhead` minutes. Takes the whole stop: some
    /// answer with nothing while their departures sit on a platform nearby.
    func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) async throws -> [StopArrival]

    /// `departureAt` resolves the service date.
    func tripStopTimes(tripId: String, departureAt: Date, force: Bool) async throws -> [TripStopTime]
}

struct PresetDataError: LocalizedError, Hashable {
    var message: String
    var errorDescription: String? { message }
}

extension PresetDataSource {
    /// Past the caches, for refreshing a pinned plan. An empty answer is an error.
    func freshTripStopTimes(tripId: String, departureAt: Date) async throws -> [TripStopTime] {
        let times = try await tripStopTimes(tripId: tripId, departureAt: departureAt, force: true)
        if times.isEmpty { throw PresetDataError(message: "A járathoz nem érkezett időadat.") }
        return times
    }
}

/// `done` of `total` board stops have their departures.
public struct PresetLoadProgress: Hashable, Sendable {
    public var done: Int
    public var total: Int
    public var stopName: String
}

struct PresetEvaluatorConfig: Sendable {
    /// Usable departures kept per leg. The second is also the fallback for a
    /// tight transfer, so never below 2.
    var candidatesPerLeg = 2
    /// The first ride is a real choice (leave now, or later and walk straight
    /// on), so more of them are kept.
    var firstLegCandidates = 4
    /// Both directions can leave from one platform, so the first departures
    /// listed may all be heading the wrong way.
    var candidateScanLimit = 8
    var shortWindowMinutes = 60
    /// Wider lookahead for rare lines (Volán, HÉV).
    var longWindowMinutes = 180
    var tightTransferSeconds = 120
    var maxBranches = 24
    var maxDepth = 5
    /// Within the tolerance less waiting wins, beyond it the earlier arrival.
    var toleranceSeconds = 180...480
    var toleranceFraction = 0.10
    /// Charged to a tight transfer with no known fallback.
    var unknownFallbackPenaltySeconds = 300
}

/// Evaluates a routine against live departures and ranks the ways home.
///
/// Latest departure mode is deliberately not "earliest arrival wins": within a
/// tolerance that scales with the journey, less waiting wins. Earliest
/// departure mode takes the first acceptable vehicle.
public struct PresetEvaluator: Sendable {
    let source: any PresetDataSource
    var config = PresetEvaluatorConfig()

    /// Beyond this, two options are "leave now" and "leave later", not duplicates.
    private static let keepEarlierDepartureSeconds = 8 * 60

    init(source: any PresetDataSource, config: PresetEvaluatorConfig = PresetEvaluatorConfig()) {
        self.source = source
        self.config = config
    }

    public func evaluate(
        _ preset: CommutePreset,
        now: Date,
        startOffsetMinutes: Int = 0,
        force: Bool = false,
        planMode: RoutinePlanMode = .standard,
        incomingTransfer: TransferArrival? = nil,
        onProgress: (@Sendable (PresetLoadProgress) -> Void)? = nil
    ) async -> PresetEvaluation {
        let startAt = Date(epoch: now.epochSeconds + startOffsetMinutes * 60)
        let run = Run(
            source: source, config: config, startAt: startAt, force: force,
            boardStops: preset.boardStopIds.count, onProgress: onProgress
        )
        // The branch budget is shared between the roots. One root expanding into
        // all of them used to starve a later root whose bus leaves first.
        let perRoot = (config.maxBranches / preset.legs.count.atLeast(1)).atLeast(config.candidatesPerLeg)
        let roots = preset.legs.map { leg in
            (leg, max(startAt, incomingTransfer?.readyAt(leg.boardStop) ?? startAt))
        }
        await run.prefetchBoards(roots)
        var groups: [[[BranchStep]]] = []
        for (leg, earliest) in roots {
            groups.append(await run.expand(leg, earliest: earliest, depth: 0, isFirstLeg: true, budget: perRoot))
        }

        let branches = Self.interleave(groups).prefix(config.maxBranches).map(Self.branch)
        let withFallback = branches.map { self.withFallback($0, from: branches) }
        let ranked = rank(Self.dropDominated(withFallback, planMode: planMode), startAt: startAt, planMode: planMode)
            .distinct { [$0.legPath, $0.routeChain] }
        return PresetEvaluation(
            presetId: preset.id,
            evaluatedAt: now,
            startAt: startAt,
            branches: ranked,
            failures: Self.surviving(await run.failures, ranked),
            dataUnavailable: await run.dataUnavailable,
            nextDepartures: await run.firstDepartures
                .distinct { $0.tripId }
                .sorted { $0.departure.epochSeconds }
        )
    }

    // MARK: Expansion

    private actor Run {
        let source: any PresetDataSource
        let config: PresetEvaluatorConfig
        let startAt: Date
        let force: Bool
        let boardStops: Int
        let onProgress: (@Sendable (PresetLoadProgress) -> Void)?

        private struct BoardKey: Hashable { let stopId: String, window: Int }
        private var boards: [BoardKey: [StopArrival]] = [:]
        private var trips: [String: [TripStopTime]] = [:]
        private var loadedStops = Set<String>()
        private(set) var failures: [BranchFailure] = []
        /// Boarding the first vehicle stays possible even when a later
        /// connection is missing. These are not complete results.
        private(set) var firstDepartures: [BranchStep] = []
        private(set) var dataUnavailable = false
        /// Stops whose departures could not be loaded.
        private var failedStops: Set<String> = []

        init(
            source: any PresetDataSource, config: PresetEvaluatorConfig, startAt: Date, force: Bool,
            boardStops: Int, onProgress: (@Sendable (PresetLoadProgress) -> Void)?
        ) {
            self.source = source
            self.config = config
            self.startAt = startAt
            self.force = force
            self.boardStops = boardStops
            self.onProgress = onProgress
        }

        private func arrivals(_ stop: PresetStopRef, window: Int) async -> [StopArrival] {
            let key = BoardKey(stopId: stop.stopId, window: window)
            if let known = boards[key] { return known }
            let loaded = store(stop, try? await source.arrivals(at: stop, minutesAhead: window, force: force))
            boards[key] = loaded
            return loaded
        }

        private func store(_ stop: PresetStopRef, _ result: [StopArrival]?) -> [StopArrival] {
            if result == nil {
                dataUnavailable = true
                failedStops.insert(stop.stopId)
            }
            if let onProgress, loadedStops.insert(stop.stopId).inserted {
                onProgress(PresetLoadProgress(
                    done: loadedStops.count, total: max(boardStops, loadedStops.count), stopName: stop.name
                ))
            }
            return result ?? []
        }

        /// Every root asks for its own board anyway: loading them side by side
        /// saves waiting and adds no lookups.
        func prefetchBoards(_ roots: [(PresetLeg, Date)]) async {
            let wanted = roots
                .map { ($0.0.boardStop, shortWindow($0.1)) }
                .distinct { BoardKey(stopId: $0.0.stopId, window: $0.1) }
            guard wanted.count >= 2 else { return }
            let (source, force) = (source, force)
            var results: [Int: [StopArrival]?] = [:]
            await withTaskGroup(of: (Int, [StopArrival]?).self) { group in
                for (index, item) in wanted.enumerated() {
                    group.addTask {
                        (index, try? await source.arrivals(at: item.0, minutesAhead: item.1, force: force))
                    }
                }
                for await (index, result) in group { results[index] = result }
            }
            for (index, item) in wanted.enumerated() {
                boards[BoardKey(stopId: item.0.stopId, window: item.1)] = store(item.0, results[index] ?? nil)
            }
        }

        private func prefetchTrips(_ candidates: some Sequence<StopArrival>) async {
            let missing = candidates.filter { trips[$0.tripId] == nil }.distinct { $0.tripId }
            guard missing.count >= 2 else { return }
            let (source, force) = (source, force)
            await withTaskGroup(of: (String, [TripStopTime]).self) { group in
                for candidate in missing {
                    group.addTask {
                        (candidate.tripId, (try? await source.tripStopTimes(
                            tripId: candidate.tripId, departureAt: candidate.effectiveArrival, force: force
                        )) ?? [])
                    }
                }
                for await (tripId, times) in group { trips[tripId] = times }
            }
        }

        private func stopTimes(_ tripId: String, departureAt: Date) async -> [TripStopTime] {
            if let known = trips[tripId] { return known }
            let times = (try? await source.tripStopTimes(tripId: tripId, departureAt: departureAt, force: force)) ?? []
            trips[tripId] = times
            return times
        }

        func expand(
            _ leg: PresetLeg, earliest: Date, depth: Int, isFirstLeg: Bool, budget: Int
        ) async -> [[BranchStep]] {
            guard depth <= config.maxDepth else { return [] }
            let candidates = await candidates(for: leg, earliest: earliest)
            if candidates.isEmpty {
                // Without an answer nobody knows whether something leaves.
                fail(
                    leg, leg.allowedRoutes.map(\.shortName),
                    failedStops.contains(leg.boardStop.stopId) ? .tripDataUnavailable : .noDepartureInWindow
                )
                return []
            }

            let keep = isFirstLeg ? config.firstLegCandidates : config.candidatesPerLeg
            var usable: [BranchStep] = []
            var scanned = 0
            while usable.count < keep && scanned < candidates.count {
                // At least this many more are needed whatever they turn out to
                // be, so loading them together never fetches a trip too many.
                let wave = candidates[scanned..<min(scanned + keep - usable.count, candidates.count)]
                scanned += wave.count
                await prefetchTrips(wave)
                for candidate in wave {
                    if let step = await step(leg, candidate, earliest: earliest, isFirstLeg: isFirstLeg) {
                        usable.append(step)
                    }
                }
            }
            if isFirstLeg { firstDepartures += usable }

            var out: [[BranchStep]] = []
            for step in usable {
                if leg.next.isEmpty { out.append([step]) }
                for next in leg.next {
                    let readyAt = TransferArrival(stop: step.alightStop, at: step.arrival).readyAt(next.boardStop)
                    let tails = await expand(next, earliest: readyAt, depth: depth + 1, isFirstLeg: false, budget: budget)
                    for tail in tails {
                        out.append([step] + tail)
                        if out.count >= budget { return out }
                    }
                }
                if out.count >= budget { return out }
            }
            return out
        }

        /// The window counts from now, not from the transfer. Rounded up to half
        /// hours so transfers a few minutes apart share one lookup.
        private func offsetMinutes(_ earliest: Date) -> Int {
            (((earliest.epochSeconds - startAt.epochSeconds) / 60).atLeast(0) + 29) / 30 * 30
        }

        private func shortWindow(_ earliest: Date) -> Int { config.shortWindowMinutes + offsetMinutes(earliest) }

        /// Acceptable departures, earliest first, from the wide window when the
        /// normal one is too thin.
        private func candidates(for leg: PresetLeg, earliest: Date) async -> [StopArrival] {
            func usable(_ arrivals: [StopArrival]) -> [StopArrival] {
                arrivals
                    .filter { arrival in
                        arrival.effectiveArrival >= earliest && leg.allowedRoutes.contains { $0.matches(arrival) }
                    }
                    .sorted { $0.effectiveArrival.epochSeconds }
            }
            let short = usable(await arrivals(leg.boardStop, window: shortWindow(earliest)))
            if short.count >= config.candidatesPerLeg { return Array(short.prefix(config.candidateScanLimit)) }
            let long = usable(await arrivals(leg.boardStop, window: config.longWindowMinutes + offsetMinutes(earliest)))
            return Array((long.count > short.count ? long : short).prefix(config.candidateScanLimit))
        }

        private func fail(_ leg: PresetLeg, _ routes: [String], _ reason: PresetFailureReason) {
            failures.append(BranchFailure(legId: leg.id, boardStop: leg.boardStop, routeShortNames: routes, reason: reason))
        }

        private func step(
            _ leg: PresetLeg, _ candidate: StopArrival, earliest: Date, isFirstLeg: Bool
        ) async -> BranchStep? {
            let boardTime = candidate.effectiveArrival
            let times = await stopTimes(candidate.tripId, departureAt: boardTime)
            if times.isEmpty {
                fail(leg, [candidate.routeShortName], .tripDataUnavailable)
                return nil
            }
            // A trip can touch a stop twice: take the call closest to this
            // departure and look for the alight stop after it. That also
            // rejects vehicles heading the other way.
            let boardIndex = times.indices
                .filter { times[$0].matches(leg.boardStop) }
                .firstMin { abs(times[$0].effective.epochSeconds - boardTime.epochSeconds) } ?? 0
            guard let alightIndex = times.indices.dropFirst(boardIndex + 1)
                .first(where: { times[$0].matches(leg.alightStop) })
            else {
                fail(leg, [candidate.routeShortName], .routeNotServingAlight)
                return nil
            }

            let alight = times[alightIndex]
            // The board lists when the vehicle gets there; boarding ends when it
            // leaves, which can be minutes later at a terminus.
            let departure = max(boardTime, times[boardIndex].effectiveDeparture)
            guard alight.effective > departure else { return nil }

            let wait = (departure.epochSeconds - earliest.epochSeconds).atLeast(0)
            let matched = leg.allowedRoutes.first { $0.matches(candidate) }
            return BranchStep(
                legId: leg.id,
                boardStop: leg.boardStop,
                alightStop: leg.alightStop,
                routeShortName: candidate.routeShortName.ifBlank(matched?.shortName ?? ""),
                routeId: candidate.routeId.nonBlank,
                routeColor: matched?.color ?? candidate.routeColor,
                headsign: candidate.headsign,
                tripId: candidate.tripId,
                departure: departure,
                arrival: alight.effective,
                waitSecondsBefore: wait,
                live: candidate.predictedArrival != nil || alight.predicted != nil,
                tight: !isFirstLeg && wait < config.tightTransferSeconds,
                stopCount: alightIndex - boardIndex,
                boardStopSequence: times[boardIndex].stopSequence
            )
        }
    }

    // MARK: Assembly

    /// Round-robin over the roots, so trimming takes something off every root.
    private static func interleave<T>(_ groups: [[T]]) -> [T] {
        let longest = groups.map(\.count).max() ?? 0
        return (0..<longest).flatMap { index in groups.compactMap { $0[safe: index] } }
    }

    /// Drops complaints the plan itself disproves, and says each problem once.
    private static func surviving(_ failures: [BranchFailure], _ branches: [BranchResult]) -> [BranchFailure] {
        let working = Set(branches.flatMap { $0.steps.map { [$0.boardStop.name, $0.routeShortName] } })
        return failures
            .filter { failure in !failure.routeShortNames.contains { working.contains([failure.boardStop.name, $0]) } }
            .distinct { [$0.boardStop.name] + Set($0.routeShortNames).sorted() }
    }

    private static func branch(_ steps: [BranchStep]) -> BranchResult {
        BranchResult(
            id: steps.map { "\($0.legId):\($0.tripId)" }.joined(separator: "|"),
            steps: steps,
            legPath: steps.map(\.legId),
            departure: steps[0].departure,
            arrival: steps[steps.count - 1].arrival,
            totalWaitSeconds: steps.dropFirst().reduce(0) { $0 + $1.waitSecondsBefore },
            transferCount: steps.count - 1,
            live: steps.allSatisfy(\.live),
            hasTightTransfer: steps.contains(where: \.tight),
            fallbackArrival: nil,
            riskAdjustedArrival: steps[steps.count - 1].arrival
        )
    }

    /// A tight transfer is only as good as its recovery: half the time lost by
    /// catching the next vehicle instead is charged to the ranking time.
    private func withFallback(_ branch: BranchResult, from all: [BranchResult]) -> BranchResult {
        guard let tight = branch.steps.firstIndex(where: \.tight) else { return branch }
        let fallback = all
            .filter { $0.legPath == branch.legPath && $0.steps[tight].departure > branch.steps[tight].departure }
            .map(\.arrival).min()
        let penalty = fallback.map {
            (Double($0.epochSeconds - branch.arrival.epochSeconds) / 2).roundedInt.atLeast(0)
        } ?? config.unknownFallbackPenaltySeconds
        var copy = branch
        copy.fallbackArrival = fallback
        copy.riskAdjustedArrival = Date(epoch: branch.arrival.epochSeconds + penalty)
        return copy
    }

    /// Drops branches another branch of the same shape beats outright. Real
    /// trade-offs (later, but less waiting) always survive.
    private static func dropDominated(_ branches: [BranchResult], planMode: RoutinePlanMode) -> [BranchResult] {
        branches.enumerated().filter { index, candidate in
            !branches.enumerated().contains { $0.offset != index && dominates($0.element, candidate, planMode) }
        }.map(\.element)
    }

    private static func dominates(_ a: BranchResult, _ b: BranchResult, _ planMode: RoutinePlanMode) -> Bool {
        guard a.legPath == b.legPath else { return false }
        // Leaving first is the whole point of this mode.
        if planMode == .earliestDeparture && a.departure > b.departure { return false }
        // A risky connection never hides a safe one.
        if a.hasTightTransfer && !b.hasTightTransfer { return false }
        // Leaving much earlier is a choice in its own right.
        if a.departure.epochSeconds - b.departure.epochSeconds > keepEarlierDepartureSeconds { return false }
        guard a.riskAdjustedArrival <= b.riskAdjustedArrival, a.totalWaitSeconds <= b.totalWaitSeconds,
              a.transferCount <= b.transferCount else { return false }
        if a.riskAdjustedArrival < b.riskAdjustedArrival || a.totalWaitSeconds < b.totalWaitSeconds { return true }
        // Same outcome: the later one wins and leaves the earlier as a spare.
        return a.transferCount == b.transferCount && a.departure > b.departure
    }

    private func rank(_ branches: [BranchResult], startAt: Date, planMode: RoutinePlanMode) -> [BranchResult] {
        func sorted(_ list: [BranchResult], by key: (BranchResult) -> [Int]) -> [BranchResult] {
            list.stableSorted { a, b in
                let x = key(a), y = key(b)
                return x == y ? nil : x.lexicographicallyPrecedes(y)
            }
        }
        if planMode == .earliestDeparture {
            return sorted(branches) {
                [$0.departure.epochSeconds, $0.riskAdjustedArrival.epochSeconds, $0.transferCount, $0.totalWaitSeconds]
            }
        }
        let byArrival = branches.sorted { $0.riskAdjustedArrival.epochSeconds }
        guard let best = byArrival.first else { return [] }
        let journey = Double(best.arrival.epochSeconds - startAt.epochSeconds)
        let tolerance = (journey * config.toleranceFraction).roundedInt.clamped(to: config.toleranceSeconds)
        let cutoff = best.riskAdjustedArrival.epochSeconds + tolerance
        let close = byArrival.filter { $0.riskAdjustedArrival.epochSeconds <= cutoff }
        let rest = byArrival.filter { $0.riskAdjustedArrival.epochSeconds > cutoff }
        return sorted(close) {
            [$0.totalWaitSeconds, $0.transferCount, $0.arrival.epochSeconds, -$0.departure.epochSeconds]
        } + rest
    }
}
