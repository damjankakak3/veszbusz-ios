import Foundation

/// A trip's timetable laid along its line: when the vehicle is due at any point,
/// and where it is due at any moment. Even pace is assumed between stops.
public final class TripTimetable: Sendable {
    public let geometry: RouteGeometry
    /// Due time per stop, epoch seconds; never decreasing.
    private let due: [Int]
    private let departures: [Int]

    private init(geometry: RouteGeometry, due: [Int], departures: [Int]) {
        self.geometry = geometry
        self.due = due
        self.departures = departures
    }

    public static func create(stops: [JourneyStop], shape: [GeoPt]?) -> TripTimetable? {
        guard stops.count >= 2, let geometry = RouteGeometry.build(stops: stops, shape: shape) else { return nil }
        let raw = stops.map(\.scheduledArrival.epochSeconds)
        if raw.contains(where: { $0 <= 0 }) { return nil }
        var last = Int.min
        var due: [Int] = [], departures: [Int] = []
        for (i, stop) in stops.enumerated() {
            due.append(max(raw[i], last))
            departures.append(max(due[i], stop.scheduledDeparture.epochSeconds))
            last = departures[i]
        }
        guard due[due.lastIndex] > due[0] else { return nil }
        return TripTimetable(geometry: geometry, due: due, departures: departures)
    }

    private func clamp(_ index: Int) -> Int { index.clamped(to: 0...due.lastIndex) }

    public func due(at stopIndex: Int) -> Int { due[clamp(stopIndex)] }
    public func departure(at stopIndex: Int) -> Int { departures[clamp(stopIndex)] }
    public func stopMeters(_ stopIndex: Int) -> Double { geometry.stopMeters[clamp(stopIndex)] }

    /// When the vehicle is due `meters` along the line, epoch seconds.
    public func dueTime(at meters: Double) -> Double {
        let m = geometry.stopMeters
        if meters <= m[0] { return Double(due[0]) }
        for i in 0..<m.lastIndex where meters <= m[i + 1] {
            let span = m[i + 1] - m[i]
            if span <= 0 { return Double(due[i + 1]) }
            return Double(departures[i]) + (meters - m[i]) / span * Double(due[i + 1] - departures[i])
        }
        return Double(due[due.lastIndex])
    }

    /// Where the vehicle is due at `epochSeconds`, meters along the line.
    public func dueMeters(at epochSeconds: Double) -> Double {
        let m = geometry.stopMeters
        if epochSeconds <= Double(due[0]) { return m[0] }
        for i in 0..<due.lastIndex {
            if epochSeconds <= Double(departures[i]) { return m[i] }
            if epochSeconds < Double(due[i + 1]) {
                let span = Double(due[i + 1] - departures[i])
                if span <= 0 { return m[i + 1] }
                return m[i] + (epochSeconds - Double(departures[i])) / span * (m[i + 1] - m[i])
            }
        }
        return m[m.lastIndex]
    }

    /// Standing at a stop with a dwell fits an interval, not one arrival time.
    public func delay(at meters: Double, epochSeconds: Double, previousDelay: Int, accuracyMeters: Double) -> Int {
        let dwelling = due.indices
            .filter { departures[$0] > due[$0] && abs(stopMeters($0) - meters) <= accuracyMeters }
            .firstMin { abs(stopMeters($0) - meters) }
        let expected = dwelling.map {
            (epochSeconds - Double(previousDelay)).clamped(to: Double(due[$0])...Double(departures[$0]))
        } ?? dueTime(at: meters)
        return (epochSeconds - expected).roundedInt
    }
}

extension Array<Fix> {
    /// The newest `limit` positions at least three seconds apart. The phone sends
    /// one every second, and a bus in traffic barely moves in four of those.
    func spaced(limit: Int, gapMs: Int = 2_900) -> [Fix] {
        var kept: [Fix] = []
        for fix in reversed() where kept.count < limit {
            if let newer = kept.last, newer.timeMs - fix.timeMs < gapMs { continue }
            kept.append(fix)
        }
        return kept.reversed()
    }
}

/// Whether the phone rides a trip that sends no live data: its latest fixes lie
/// on the line past the boarding stop and keep moving forward.
public enum ScheduleBoarding {
    public static let maxFixAccuracyMeters = 50.0
    public static let maxOffsetMeters = 60.0
    public static let minPastBoardMeters = 150.0
    private static let minTravelMeters = 40.0
    private static let backwardSlackMeters = 30.0
    private static let searchBehindMeters = 100.0
    private static let searchAheadMeters = 6_000.0
    private static let traceFixes = 4

    /// Meters along the line reached, or nil when the trace does not ride this trip.
    public static func riddenMeters(_ timetable: TripTimetable, boardIndex: Int, fixes: [Fix]) -> Double? {
        let trace = fixes
            .filter { ($0.accuracyMeters ?? .greatestFiniteMagnitude) <= maxFixAccuracyMeters }
            .sorted(on: \.timeMs)
            .spaced(limit: traceFixes)
        guard trace.count >= 3 else { return nil }
        let line = timetable.geometry.line
        let board = timetable.stopMeters(boardIndex)
        let from = line.segment(at: (board - searchBehindMeters).atLeast(0))
        let to = line.segment(at: board + searchAheadMeters)
        let hits = trace.map { line.project(GeoPt(lat: $0.lat, lon: $0.lon), fromSegment: from, toSegment: to) }
        guard hits.allSatisfy({ $0.offsetMeters <= maxOffsetMeters }) else { return nil }
        let along = hits.map(\.metersAlong)
        if zip(along, along.dropFirst()).contains(where: { $1 < $0 - backwardSlackMeters }) { return nil }
        guard let first = along.first, let last = along.last, last >= board + minPastBoardMeters,
              last - first >= minTravelMeters else { return nil }
        return last
    }
}

/// Position of a vehicle without live data: its timetable shifted by an
/// estimated delay. The phone corrects the delay only on solid evidence:
/// several accurate fixes in a row on the line, moving forward at a believable
/// speed and agreeing with each other.
public struct ScheduleRideEstimator: Sendable {
    public let timetable: TripTimetable
    public let boardIndex: Int
    /// Where the ride ends; can change mid-ride with `retarget`.
    public private(set) var alightIndex: Int
    public private(set) var delaySeconds: Int
    /// How long after its time the ride goes on when nobody knows where the phone is: underground the vehicle may be held up too.
    public var graceSeconds = 0

    private let boardMeters: Double
    private var alightMeters: Double
    private var shownMeters: Double
    private var run: [Sample] = []
    private var lastFixMs = Int.min
    private var lastCommitMs: Int?
    private var committedMeters: Double?
    /// Outer nil: not worked out yet.
    private var earlierPass: Double??

    public static let maxFixAccuracyMeters = 35.0
    public static let delayRange = -5 * 60...60 * 60
    private static let maxOffsetMeters = 45.0
    private static let maxSpeedMps = 30.0
    private static let backwardSlackMeters = 20.0
    private static let maxRunGapSeconds = 60.0
    private static let runCount = 3...5
    private static let minRunSpanMs = 8_000
    private static let agreementSeconds = 90
    private static let rateSlackSeconds = 60
    private static let atStopMeters = 40.0
    private static let searchBehindMeters = 300.0
    private static let searchAheadMeters = 3_000.0
    private static let freshFixMs = 30_000
    private static let arrivalFixAccuracyMeters = 60.0
    private static let atAlightMeters = 80.0
    private static let passStepMeters = 20.0
    private static let arrivalOffsetMeters = 100.0
    private static let notThereYetMeters = 300.0

    private struct Sample { let meters: Double, timeMs: Int, accuracy: Double, delay: Int }

    public init(timetable: TripTimetable, boardIndex: Int, alightIndex: Int, initialDelaySeconds: Int) {
        self.timetable = timetable
        self.boardIndex = boardIndex
        self.alightIndex = alightIndex
        delaySeconds = initialDelaySeconds.clamped(to: Self.delayRange)
        boardMeters = timetable.stopMeters(boardIndex)
        alightMeters = max(boardMeters, timetable.stopMeters(alightIndex))
        shownMeters = boardMeters
    }

    /// Ends the ride at another stop; the estimate never runs past it.
    public mutating func retarget(_ alightIndex: Int) {
        self.alightIndex = alightIndex
        alightMeters = max(boardMeters, timetable.stopMeters(alightIndex))
        shownMeters = min(shownMeters, alightMeters)
        earlierPass = nil
    }

    /// Takes a phone fix into account; true when it moved the delay.
    @discardableResult
    public mutating func offer(_ fix: Fix) -> Bool {
        guard fix.timeMs > lastFixMs else { return false }
        lastFixMs = fix.timeMs
        guard let accuracy = fix.accuracyMeters, accuracy <= Self.maxFixAccuracyMeters else { return false }
        guard let meters = project(fix, maxOffset: Self.maxOffsetMeters) else {
            run = [] // off the line: whatever run was building is broken
            return false
        }
        let delay = timetable.delay(
            at: meters, epochSeconds: Double(fix.timeMs) / 1000, previousDelay: delaySeconds, accuracyMeters: accuracy
        )
        let sample = Sample(meters: meters, timeMs: fix.timeMs, accuracy: accuracy, delay: delay)
        if let previous = run.last, !Self.consistent(previous, sample) { run = [] }
        run = (run + [sample]).suffix(Self.runCount.upperBound)
        return commit()
    }

    /// Meters along the line; only a fix-backed correction moves it back.
    public mutating func position(atMs nowMs: Int) -> Double {
        let due = timetable.dueMeters(at: Double(nowMs) / 1000 - Double(delaySeconds)).clamped(to: boardMeters...alightMeters)
        shownMeters = max(shownMeters, due)
        return shownMeters
    }

    /// The stop last passed, or the one the vehicle is at.
    public func currentStopIndex(_ meters: Double) -> Int {
        let m = timetable.geometry.stopMeters
        return m.indices.dropFirst(boardIndex).last { $0 <= alightIndex && m[$0] <= meters + Self.atStopMeters } ?? boardIndex
    }

    /// Where the line last came near the alight stop before its final approach:
    /// a loop ending across the road from where it started. Nil when never.
    private func findEarlierPass() -> Double? {
        let line = timetable.geometry.line
        let stop = line.point(at: alightMeters)
        func gap(_ meters: Double) -> Double {
            let point = line.point(at: meters)
            return distanceMeters(point.lat, point.lon, stop.lat, stop.lon)
        }
        var meters = alightMeters
        while gap(meters) <= 2 * Self.atAlightMeters {
            meters -= Self.passStepMeters
            if meters < boardMeters { return nil }
        }
        while meters >= boardMeters {
            if gap(meters) <= Self.atAlightMeters { return meters }
            meters -= Self.passStepMeters
        }
        return nil
    }

    /// The phone is at the alight stop, or the timetable says so and a fresh fix
    /// does not put the phone clearly before it.
    public mutating func reachedAlight(fix: Fix?, alight: GeoPt?, nowMs: Int) -> Bool {
        if let fix, nowMs - fix.timeMs <= Self.freshFixMs,
           (fix.accuracyMeters ?? .greatestFiniteMagnitude) <= Self.arrivalFixAccuracyMeters {
            if let alight, distanceMeters(fix.lat, fix.lon, alight.lat, alight.lon) <= Self.atAlightMeters,
               isPastEarlierPass(nowMs) { return true }
            if let along = project(fix, maxOffset: Self.arrivalOffsetMeters),
               along < alightMeters - Self.notThereYetMeters { return false }
            return position(atMs: nowMs) >= alightMeters - Self.atStopMeters
        }
        return timetable.dueMeters(at: Double(nowMs) / 1000 - Double(delaySeconds + graceSeconds)) >= alightMeters - Self.atStopMeters
    }

    private mutating func isPastEarlierPass(_ nowMs: Int) -> Bool {
        if earlierPass == nil { earlierPass = .some(findEarlierPass()) }
        guard let pass = earlierPass ?? nil else { return true }
        return position(atMs: nowMs) >= (pass + alightMeters) / 2
    }

    /// `journey` with the estimated position, predictions and stop states.
    public mutating func apply(to journey: OnboardJourney, nowMs: Int) -> OnboardJourney {
        let meters = position(atMs: nowMs)
        let current = currentStopIndex(meters)
        var copy = journey
        for i in copy.stops.indices {
            let stop = journey.stops[i]
            copy.stops[i].predictedArrival = Date(epoch: stop.scheduledArrival.epochSeconds + delaySeconds)
            copy.stops[i].predictedDeparture = Date(epoch: stop.scheduledDeparture.epochSeconds + delaySeconds)
            copy.stops[i].status = i < current ? .passed : i == current ? .current : i == alightIndex ? .destination : .upcoming
        }
        let line = timetable.geometry.line
        let point = line.point(at: meters)
        copy.vehicle.lat = point.lat
        copy.vehicle.lon = point.lon
        copy.vehicle.bearing = line.bearing(at: meters)
        copy.vehicle.scheduleDeviation = delaySeconds
        copy.vehicle.lastUpdate = nil
        copy.vehicle.stale = false
        copy.vehicle.approachesStop = meters > timetable.stopMeters(current) + Self.atStopMeters
        copy.currentStopIndex = current
        copy.destinationStopIndex = alightIndex
        copy.estimatedArrivalAtDestination = copy.stops[safe: alightIndex]?.effectiveArrival
        copy.scheduleOnly = true
        return copy
    }

    private func project(_ fix: Fix, maxOffset: Double) -> Double? {
        let line = timetable.geometry.line
        let known = committedMeters ?? boardMeters
        let from = (max(boardMeters, known) - Self.searchBehindMeters).atLeast(0)
        let to = max(shownMeters, known) + Self.searchAheadMeters
        let projection = line.project(
            GeoPt(lat: fix.lat, lon: fix.lon), fromSegment: line.segment(at: from), toSegment: line.segment(at: to)
        )
        return projection.offsetMeters <= maxOffset ? projection.metersAlong : nil
    }

    /// Could the vehicle have moved from `a` to `b`?
    private static func consistent(_ a: Sample, _ b: Sample) -> Bool {
        let seconds = Double(b.timeMs - a.timeMs) / 1000
        guard seconds > 0, seconds <= maxRunGapSeconds else { return false }
        let moved = b.meters - a.meters
        let slack = a.accuracy + b.accuracy
        return moved >= -(backwardSlackMeters + slack) && moved <= maxSpeedMps * seconds + slack
    }

    private mutating func commit() -> Bool {
        guard run.count >= Self.runCount.lowerBound, let first = run.first, let last = run.last,
              last.timeMs - first.timeMs >= Self.minRunSpanMs else { return false }
        let median = run.map(\.delay).sorted()[run.count / 2]
        if run.contains(where: { abs($0.delay - median) > Self.agreementSeconds }) { return false }
        // A late bus gains delay at most as fast as time passes and makes it up
        // slowly; the first correction may fix a rough starting guess.
        let bounded = lastCommitMs.map { since in
            let elapsed = ((last.timeMs - since) / 1000).atLeast(0)
            return median.clamped(
                to: (delaySeconds - elapsed / 2 - Self.rateSlackSeconds)...(delaySeconds + elapsed + Self.rateSlackSeconds)
            )
        } ?? median
        let next = bounded.clamped(to: Self.delayRange)
        lastCommitMs = last.timeMs
        committedMeters = last.meters
        let changed = next != delaySeconds
        delaySeconds = next
        // A position the phone vouches for may pull the estimate back.
        shownMeters = timetable.dueMeters(at: Double(last.timeMs) / 1000 - Double(next)).clamped(to: boardMeters...alightMeters)
        return changed
    }
}
