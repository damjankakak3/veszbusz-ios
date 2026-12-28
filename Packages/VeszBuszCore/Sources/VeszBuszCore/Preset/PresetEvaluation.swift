import Foundation

/// One ride inside an evaluated way home. Everything the result screen needs is
/// worked out here; the views do no transit maths.
public struct BranchStep: Hashable, Sendable, Codable {
    public var legId: String
    public var boardStop: PresetStopRef
    public var alightStop: PresetStopRef
    public var routeShortName: String
    public var routeId: String?
    public var routeColor: String?
    public var headsign: String
    public var tripId: String
    /// When the vehicle leaves the board stop, predicted when available.
    public var departure: Date
    /// When it reaches the alight stop, predicted when available.
    public var arrival: Date
    /// Seconds waited before boarding: since the start on the first leg, since
    /// the previous arrival on a transfer. Walking is never counted.
    public var waitSecondsBefore: Int
    public var live: Bool
    /// Transfer with little time to spare.
    public var tight: Bool
    public var stopCount: Int
    /// A refreshed pinned plan reaches this transfer after the vehicle leaves.
    public var missedConnection: Bool = false
    /// Which call this is on trips that visit the same stop more than once.
    public var boardStopSequence: Int? = nil

    public var rideSeconds: Int { arrival.epochSeconds - departure.epochSeconds }
}

/// One complete way home, from the start stop to an end stop.
public struct BranchResult: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var steps: [BranchStep]
    /// The leg ids in order: the shape of the branch.
    public var legPath: [String]
    public var departure: Date
    public var arrival: Date
    /// Standing at transfer stops only; the wait for the first bus is lead time.
    public var totalWaitSeconds: Int
    public var transferCount: Int
    public var live: Bool
    public var hasTightTransfer: Bool
    /// Where missing the tight transfer would get you, when known.
    public var fallbackArrival: Date?
    /// Arrival used for ranking: a tight transfer is charged for its risk.
    public var riskAdjustedArrival: Date

    public var endStop: PresetStopRef { steps[steps.count - 1].alightStop }
    public var routeChain: [String] { steps.map(\.routeShortName) }
    public var totalSeconds: Int { arrival.epochSeconds - departure.epochSeconds }
    public var hasMissedConnection: Bool { steps.contains(where: \.missedConnection) }
}

/// Why a branch could not be evaluated; shown in its place, never swallowed.
public enum PresetFailureReason: String, Sendable, Hashable, Codable {
    /// Nothing acceptable leaves in the lookahead window.
    case noDepartureInWindow
    /// There are departures, but none of them calls at the alight stop.
    case routeNotServingAlight
    case tripDataUnavailable
}

public struct BranchFailure: Hashable, Sendable, Codable {
    public var legId: String
    public var boardStop: PresetStopRef
    public var routeShortNames: [String]
    public var reason: PresetFailureReason
}

public struct PresetEvaluation: Hashable, Sendable, Codable {
    public var presetId: String
    public var evaluatedAt: Date
    /// Nothing leaving before this counts.
    public var startAt: Date
    /// Best first, near-identical branches collapsed.
    public var branches: [BranchResult]
    public var failures: [BranchFailure]
    /// A departure lookup failed, so a missing branch may be a network problem.
    public var dataUnavailable: Bool = false
    /// Every usable first ride, one per trip, soonest first, including those
    /// `branches` drops because a later bus gets you there just as soon.
    public var nextDepartures: [BranchStep] = []

    public var best: BranchResult? { branches.first }
    public var alternatives: [BranchResult] { Array(branches.dropFirst()) }
}

/// What "best" means when one option leaves sooner and another arrives sooner.
public enum RoutinePlanMode: Int, Sendable, Hashable, Codable, CaseIterable {
    /// Leave as late as you can for the same result; waiting at a transfer costs.
    case latestDeparture = 0
    /// Leave on the first vehicle the routine accepts, full stop.
    case earliestDeparture = 1

    public static let standard = RoutinePlanMode.latestDeparture
}
