import Foundation

/// Where a GPS trace sits on a trip without live data, and how late it runs.
public struct TimetableRideFit: Hashable, Sendable {
    public var metersAlong: Double
    public var delaySeconds: Int
    /// The stop the rider is at or last passed.
    public var stopIndex: Int
    /// The trace moved forward; without that the direction is unknown.
    public var moving: Bool

    /// For display; negative is early.
    public var delayMinutes: Int { VeszBuszCore.delayMinutes(seconds: delaySeconds) }
}

public struct TimetableRideCandidate: Sendable {
    public var journey: OnboardJourney
    public var timetable: TripTimetable
    public var fit: TimetableRideFit
    /// The trip has a fresh live vehicle near the phone after all: track that.
    public var liveVehicle: TrackedVehicle? = nil
}

public enum TimetableRideDecision: Sendable {
    case start(TimetableRideCandidate)
    case ask([TimetableRideCandidate])
    case none
}

/// Finds the ride from the phone alone when FUTÁR has no live vehicle for it:
/// the trace has to lie on the trip's line, move forward along it, at a time
/// the timetable allows with a believable delay.
public enum TimetableRideMatcher {
    public static let maxFixAccuracyMeters = 50.0
    public static let maxOffsetMeters = 45.0
    /// Buses do run ahead of the timetable; the estimator has the same floor.
    public static let delayRange = ScheduleRideEstimator.delayRange.lowerBound...1800
    private static let minFixes = 3
    private static let maxFixes = 12
    private static let backwardSlackMeters = 30.0
    private static let searchBehindMeters = 100.0
    private static let searchAheadMeters = 1_000.0
    private static let minTravelMeters = 40.0
    private static let maxSpeedMps = 30.0
    private static let atStopMeters = 40.0
    private static let endMeters = 30.0
    private static let maxVehicleOffsetMeters = 100.0
    private static let sameBusDelaySlackSeconds = 45
    private static let maxWaitAtStartSeconds = 600.0

    public static func fit(_ timetable: TripTimetable, fixes: [Fix]) -> TimetableRideFit? {
        let trace = fixes.filter(isAccurate).sorted(on: \.timeMs).suffix(maxFixes)
        guard trace.count >= minFixes, let firstFix = trace.first, let lastFix = trace.last else { return nil }
        let line = timetable.geometry.line
        var along: [Double] = []
        for fix in trace {
            let from = along.last.map { line.segment(at: ($0 - searchBehindMeters).atLeast(0)) } ?? 0
            let to = along.last.map { line.segment(at: $0 + searchAheadMeters) }
            let projection = line.project(GeoPt(lat: fix.lat, lon: fix.lon), fromSegment: from, toSegment: to)
            if projection.offsetMeters > maxOffsetMeters { return nil }
            along.append(projection.metersAlong)
        }
        // Against the furthest point so far, not the previous fix: at 1 Hz a
        // bus going the other way steps back only about 8 m per fix.
        var furthest = along[0]
        for meters in along {
            if meters < furthest - backwardSlackMeters { return nil }
            furthest = max(furthest, meters)
        }
        let meters = along[along.lastIndex]
        let lastStop = timetable.geometry.stopMeters.lastIndex
        if meters >= timetable.stopMeters(lastStop) - endMeters { return nil }
        let travel = meters - along[0]
        let seconds = Double(lastFix.timeMs - firstFix.timeMs) / 1000
        if seconds > 0 && travel / seconds > maxSpeedMps { return nil }

        let at = Double(lastFix.timeMs) / 1000
        let start = Double(timetable.departure(at: 0))
        let delay: Int
        if meters <= timetable.stopMeters(0) + atStopMeters && at < start {
            if start - at > maxWaitAtStartSeconds { return nil }
            delay = 0
        } else {
            delay = timetable.delay(at: meters, epochSeconds: at, previousDelay: 0, accuracyMeters: atStopMeters)
        }
        guard delayRange.contains(delay) else { return nil }
        let stopIndex = (0...lastStop).last { timetable.stopMeters($0) <= meters + atStopMeters } ?? 0
        return TimetableRideFit(
            metersAlong: meters, delaySeconds: delay, stopIndex: stopIndex, moving: travel >= minTravelMeters
        )
    }

    /// Whether there are enough accurate fixes to place on any trip.
    public static func hasUsableTrace(_ fixes: [Fix]) -> Bool { fixes.filter(isAccurate).count >= minFixes }

    private static func isAccurate(_ fix: Fix) -> Bool {
        (fix.accuracyMeters ?? .greatestFiniteMagnitude) <= maxFixAccuracyMeters
    }

    /// The phone can't tell apart trips that all fit, so with more than one the
    /// rider picks, closest to its timetable first. A trace that stood still
    /// shows no direction, so even a single fit is only offered.
    public static func decide(_ candidates: [TimetableRideCandidate]) -> TimetableRideDecision {
        let distinct = candidates.distinct { $0.journey.tripId }.sorted { abs($0.fit.delaySeconds) }
        guard let first = distinct.first else { return .none }
        return distinct.count == 1 && first.fit.moving ? .start(first) : .ask(distinct)
    }

    /// Whether a reported vehicle is the rider's bus. FUTÁR places a stand-in
    /// on time where the timetable says; the real bus shows the delay the phone
    /// measured. Comparing delays holds however old the report is.
    public static func liveMatches(_ timetable: TripTimetable, riderDelaySeconds: Int, vehicle: TrackedVehicle) -> Bool {
        guard let reported = vehicle.lastUpdate, vehicle.hasValidLocation else { return false }
        let projection = timetable.geometry.line.project(GeoPt(lat: vehicle.lat, lon: vehicle.lon))
        guard projection.offsetMeters <= maxVehicleOffsetMeters else { return false }
        let delay = timetable.delay(
            at: projection.metersAlong, epochSeconds: Double(reported.epochSeconds),
            previousDelay: riderDelaySeconds, accuracyMeters: atStopMeters
        )
        return abs(delay - riderDelaySeconds) <= sameBusDelaySlackSeconds
    }
}
