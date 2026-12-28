import Foundation

/// Where the rider is within a running routine.
public enum RoutinePhase: Hashable, Sendable {
    /// Just started: finding out whether they are at a stop, walking or riding.
    case locating
    case approaching(Approaching)
    case waiting(Waiting)
    case riding(Riding)
    case arrived(stop: PresetStopRef, at: Date)

    /// On the way to the nearest routine stops, where `legs` board (empty: the first legs).
    public struct Approaching: Hashable, Sendable {
        public var stops: [PresetStopRef]
        public var legs: [PresetLeg] = []
    }

    /// At a routine stop, waiting for any of `legs`.
    public struct Waiting: Hashable, Sendable {
        public var stop: PresetStopRef
        public var legs: [PresetLeg]
        /// After a ride.
        public var transfer: Bool
        /// Later alight options on the vehicle just left, in case they stayed on.
        public var stayOn: StayOn?
        /// Off at an end stop; only staying on the vehicle would lead further.
        public var isEnd: Bool { legs.isEmpty }
        /// Every choice at this transfer, kept while walking between its stops.
        public var choices: [PresetLeg]

        public init(stop: PresetStopRef, legs: [PresetLeg], transfer: Bool, stayOn: StayOn? = nil, choices: [PresetLeg]? = nil) {
            self.stop = stop
            self.legs = legs
            self.transfer = transfer
            self.stayOn = stayOn
            self.choices = choices ?? legs
        }
    }

    public struct Riding: Hashable, Sendable {
        public var leg: PresetLeg
        public var tripId: String
        public var vehicleId: String
        /// The board stop on the trip, -1 when unknown.
        public var boardIndex: Int = -1
        /// The shorter alternative this same physical ride supersedes.
        public var replacedRide: RiddenLeg? = nil
        /// The vehicle passed the leg's destination without confirmed alighting.
        public var overshot: Bool = false
        /// No live vehicle: the ride follows the timetable, corrected by the phone.
        public var scheduleOnly: Bool = false
    }
}

/// The vehicle just left and the legs it would still serve.
public struct StayOn: Hashable, Sendable {
    public var tripId: String
    public var vehicleId: String
    public var legs: [PresetLeg]
    public var boardIndex: Int = -1
    /// Timetable and last delay, kept while GPS proves whether they stayed on.
    public var scheduleJourney: OnboardJourney? = nil
}

/// A finished ride, for the summary and the share link.
public struct RiddenLeg: Hashable, Sendable {
    public var legId: String
    public var route: TransitRoute
    public var headsign: String
    public var boardName: String
    public var alightName: String
    public var departure: Date?
    public var arrival: Date?
    public var stopCount: Int? = nil
}

public struct RoutineTrackingState: Hashable, Sendable {
    public var preset: CommutePreset
    public var phase: RoutinePhase
    public var ridden: [RiddenLeg] = []
    /// Latest evaluation from the current point on.
    public var evaluation: PresetEvaluation? = nil
    /// A detected vehicle that is not part of the routine, awaiting an answer.
    public var offRoutine: TrackedVehicle? = nil
    public var startedAt: Date
    /// Location is missing or too inaccurate to decide anything.
    public var noLocation: Bool = false
    /// Why tracking the last ride stopped, until seen.
    public var rideLost: String? = nil
    /// An overshot ride was lost; the rider can confirm getting off.
    public var alightingUnconfirmed: Bool = false
    /// Departures without live data, kept a while past their time: Volán and
    /// HÉV trips often run late with nobody knowing it.
    public var noLiveDepartures: [BranchStep] = []

    /// The next vehicles for `legIds` (any leg when nil), one per trip, soonest
    /// first. Keeps the earlier bus a later one makes redundant in the plan.
    public func nextDepartures(_ legIds: Set<String>? = nil) -> [BranchStep] {
        var planned = evaluation?.nextDepartures ?? []
        if planned.isEmpty { planned = evaluation?.branches.compactMap(\.steps.first) ?? [] }
        return (planned + noLiveDepartures)
            .filter { legIds?.contains($0.legId) ?? true }
            .distinct { $0.tripId }
            .sorted { $0.departure.epochSeconds }
    }

    /// Departures the rider can confirm boarding by hand.
    public func manualBoardingCandidates(_ legIds: Set<String>, now: Date) -> [BranchStep] {
        noLiveDepartures.filter { legIds.contains($0.legId) && $0.boardableWithoutLive(now: now) }
    }
}

extension BranchStep {
    /// A departure without live data this far behind its time can still be coming.
    public static let noLiveGraceSeconds = 20 * 60
    /// "Felszálltam" is offered from this long before the scheduled departure.
    public static let noLiveEarlySeconds = 3 * 60

    public func boardableWithoutLive(now: Date) -> Bool {
        !live && (-Self.noLiveEarlySeconds...Self.noLiveGraceSeconds).contains(now.epochSeconds - departure.epochSeconds)
    }
}

public enum RoutineEnd: Sendable { case arrived, stopped, handedOver }
