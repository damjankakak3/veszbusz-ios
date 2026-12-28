import Foundation

public struct PinnedRoutineRefreshError: LocalizedError, Hashable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Refreshes only the vehicles of a pinned plan. Branch order, routes and trip
/// ids stay as they are, and nothing is published until every trip has loaded.
public struct PinnedRoutineRefresher: Sendable {
    public let source: any PresetDataSource
    public var tightTransferSeconds = 120
    public var unknownFallbackPenaltySeconds = 300
    private static let parallelTrips = 3

    public init(source: any PresetDataSource) { self.source = source }

    public func refresh(_ evaluation: PresetEvaluation, now: Date = Date()) async throws -> PresetEvaluation {
        let steps = evaluation.branches.flatMap(\.steps).distinct { $0.tripId }
        if steps.isEmpty { throw PinnedRoutineRefreshError(message: "A kitűzött tervben nincs frissíthető járat.") }
        let times = try await load(steps)
        let refreshed = try evaluation.branches.map { try refresh($0, times: times, startAt: evaluation.startAt) }
        var copy = evaluation
        copy.evaluatedAt = now
        copy.branches = refreshed.map { withFallback($0, from: refreshed) }
        copy.dataUnavailable = false
        return copy
    }

    private func load(_ steps: [BranchStep]) async throws -> [String: [TripStopTime]] {
        let source = source
        return try await withThrowingTaskGroup(of: (String, [TripStopTime]).self) { group in
            var pending = steps[...]
            func startNext() {
                guard let step = pending.popFirst() else { return }
                group.addTask {
                    do {
                        return (step.tripId, try await source.freshTripStopTimes(tripId: step.tripId, departureAt: step.departure))
                    } catch let error as CancellationError {
                        throw error
                    } catch {
                        throw PinnedRoutineRefreshError(message: "\(step.routeShortName.ifBlank("Járat")): \(error.userMessage)")
                    }
                }
            }
            for _ in 0..<Self.parallelTrips { startNext() }
            var out: [String: [TripStopTime]] = [:]
            while let (tripId, times) = try await group.next() {
                out[tripId] = times
                startNext()
            }
            return out
        }
    }

    private func refresh(
        _ branch: BranchResult, times: [String: [TripStopTime]], startAt: Date
    ) throws -> BranchResult {
        var previous: TransferArrival?
        var steps: [BranchStep] = []
        for (index, step) in branch.steps.enumerated() {
            func problem(_ text: String) -> PinnedRoutineRefreshError {
                PinnedRoutineRefreshError(message: "\(step.routeShortName): \(text)")
            }
            let times = times[step.tripId] ?? []
            guard let boardIndex = times.indices
                .filter({ times[$0].matches(step.boardStop) })
                .firstMin(by: { abs(times[$0].effectiveDeparture.epochSeconds - step.departure.epochSeconds) })
            else { throw problem("az indulási megálló nem található a friss adatokban.") }
            guard let alightIndex = times.indices.dropFirst(boardIndex + 1).first(where: { times[$0].matches(step.alightStop) })
            else { throw problem("az érkezési megálló nem található a friss adatokban.") }

            let board = times[boardIndex], alight = times[alightIndex]
            guard alight.effective > board.effectiveDeparture else {
                throw problem("hibás indulási vagy érkezési idő érkezett.")
            }
            let earliest = previous?.readyAt(step.boardStop) ?? startAt
            let wait = board.effectiveDeparture.epochSeconds - earliest.epochSeconds
            var updated = step
            updated.departure = board.effectiveDeparture
            updated.arrival = alight.effective
            updated.waitSecondsBefore = wait.atLeast(0)
            updated.live = board.predicted != nil || board.predictedDeparture != nil || alight.predicted != nil
            updated.tight = index > 0 && wait < tightTransferSeconds
            updated.stopCount = alightIndex - boardIndex
            updated.missedConnection = index > 0 && wait < 0
            updated.boardStopSequence = board.stopSequence
            steps.append(updated)
            previous = TransferArrival(stop: updated.alightStop, at: updated.arrival)
        }

        guard let first = steps.first, let last = steps.last else { return branch }
        let penalty = (branch.riskAdjustedArrival.epochSeconds - branch.arrival.epochSeconds).atLeast(0)
        var copy = branch
        copy.steps = steps
        copy.departure = first.departure
        copy.arrival = last.arrival
        copy.totalWaitSeconds = steps.dropFirst().reduce(0) { $0 + $1.waitSecondsBefore }
        copy.live = steps.allSatisfy(\.live)
        copy.hasTightTransfer = steps.contains(where: \.tight)
        copy.riskAdjustedArrival = Date(epoch: last.arrival.epochSeconds + penalty)
        return copy
    }

    private func withFallback(_ branch: BranchResult, from all: [BranchResult]) -> BranchResult {
        var copy = branch
        guard let tight = branch.steps.firstIndex(where: { $0.tight && !$0.missedConnection }) else {
            copy.fallbackArrival = nil
            copy.riskAdjustedArrival = branch.arrival
            return copy
        }
        // Useful only if its replacement vehicle and every later connection are
        // still reachable after live delays.
        let fallback = all
            .filter { $0.id != branch.id && $0.legPath == branch.legPath && $0.steps.count > tight }
            .filter { $0.steps[tight].departure > branch.steps[tight].departure }
            .filter { !$0.steps.dropFirst(tight).contains(where: \.missedConnection) }
            .map(\.arrival).min()
        let penalty = fallback.map { (($0.epochSeconds - branch.arrival.epochSeconds) / 2).atLeast(0) }
            ?? unknownFallbackPenaltySeconds
        copy.fallbackArrival = fallback
        copy.riskAdjustedArrival = Date(epoch: branch.arrival.epochSeconds + penalty)
        return copy
    }
}
