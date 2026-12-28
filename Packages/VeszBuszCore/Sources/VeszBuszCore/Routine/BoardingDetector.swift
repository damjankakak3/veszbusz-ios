import Foundation

/// One phone location sample.
public struct Fix: Hashable, Sendable {
    public var lat: Double
    public var lon: Double
    public var accuracyMeters: Double?
    public var timeMs: Int
    public var speedMps: Double?

    public init(lat: Double, lon: Double, accuracyMeters: Double? = nil, timeMs: Int, speedMps: Double? = nil) {
        self.lat = lat
        self.lon = lon
        self.accuracyMeters = accuracyMeters
        self.timeMs = timeMs
        self.speedMps = speedMps
    }

    public func distance(to stop: PresetStopRef) -> Double { distanceMeters(lat, lon, stop.lat, stop.lon) }
}

/// Decides from phone fixes and vehicle positions whether the rider got on.
enum BoardingDetector {
    /// Fixes worse than this say nothing about who is on which bus.
    static let maxAccuracyMeters = 60.0
    /// A fix this far from the stop means the rider left it.
    static let leftStopMeters = 80.0
    /// Walking tops out around 2 m/s; buses pass 3 quickly.
    static let movingSpeedMps = 3.0
    static let vehicleMaxAgeSeconds = 120
    /// The feed can report a moving bus over 500 m behind the phone.
    private static let matcherReachMeters = 800.0
    private static let nearbyReachMeters = 150.0
    private static let candidateMaxAgeSeconds = 180
    private static let baseMatchMeters = 90.0
    private static let movingWindowMs = 25_000
    private static let movingDisplacementMeters = 70.0
    private static let speedTrustAccuracyMeters = 35.0
    private static let defaultAccuracyMeters = 30.0

    static func usable(_ fix: Fix?) -> Bool {
        guard let fix else { return false }
        return (fix.accuracyMeters ?? 0) <= maxAccuracyMeters
    }

    /// Riding something: two fast fixes in a row, or real ground covered in the
    /// last seconds. Old samples can't outvote a phone standing still since.
    static func isMoving(_ fixes: [Fix]) -> Bool {
        let recent = fixes.sorted(on: \.timeMs)
        guard let last = recent.last else { return false }
        // A speed from a vague fix is as noisy as the fix itself.
        let fast = recent.suffix(3).filter {
            last.timeMs - $0.timeMs <= movingWindowMs && ($0.accuracyMeters ?? 0) <= speedTrustAccuracyMeters
                && ($0.speedMps ?? 0) >= movingSpeedMps
        }
        if fast.count >= 2 { return true }
        guard let start = recent.first(where: { last.timeMs - $0.timeMs <= movingWindowMs }), start != last else { return false }
        // Two 40 m fixes of a phone lying still can land 80 m apart.
        return distanceMeters(start.lat, start.lon, last.lat, last.lon) >= max(movingDisplacementMeters, errorSpan(start, last))
    }

    /// How far apart two fixes of a standing phone can plausibly be.
    static func errorSpan(_ a: Fix, _ b: Fix) -> Double {
        (a.accuracyMeters ?? defaultAccuracyMeters) + (b.accuracyMeters ?? defaultAccuracyMeters)
    }

    static func leftStop(_ fix: Fix, _ stop: PresetStopRef) -> Bool {
        stop.lat != 0 && fix.distance(to: stop) >= leftStopMeters
    }

    /// The routine vehicle the rider most likely sits on. BKK's matcher already
    /// compared its vehicles with the phone's trace, so those may be much
    /// further off than ones merely found nearby.
    static func rideCandidate(
        _ vehicles: [TrackedVehicle], fix: Fix, bearing: Double?, now: Date, fromMatcher: Bool
    ) -> TrackedVehicle? {
        VehicleMatching.rank(
            vehicles, lat: fix.lat, lon: fix.lon, accuracyMeters: fix.accuracyMeters ?? defaultAccuracyMeters,
            bearing: bearing, now: now, maxAgeSeconds: candidateMaxAgeSeconds,
            maxDistanceMeters: fromMatcher ? matcherReachMeters : nearbyReachMeters
        ).first?.vehicle
    }

    /// The phone was at the stop and stayed while the vehicle moved away.
    static func separatedAtDestination(
        _ fixes: [Fix], stop: PresetStopRef, vehicle: TrackedVehicle, rideStartedMs: Int, now: Date
    ) -> Bool {
        guard stop.hasCoordinates, vehicle.hasValidLocation,
              vehicle.hasFreshPosition(now: now, maxAgeSeconds: vehicleMaxAgeSeconds) else { return false }
        let nowMs = now.epochMs
        let trace = fixes
            .filter { $0.timeMs >= rideStartedMs && (0...120_000).contains(nowMs - $0.timeMs) && usable($0) }
            .sorted(on: \.timeMs)
        func accuracy(_ fix: Fix) -> Double { fix.accuracyMeters ?? defaultAccuracyMeters }
        guard trace.contains(where: { $0.distance(to: stop) + accuracy($0) <= 120 }) else { return false }
        let recent = trace.filter { nowMs - $0.timeMs <= 30_000 }.suffix(2)
        guard let a = recent.first, let b = recent.last, a.timeMs != b.timeMs else { return false }
        return recent.allSatisfy { fix in
            fix.distance(to: stop) + accuracy(fix) <= 250
                && distanceMeters(fix.lat, fix.lon, vehicle.lat, vehicle.lon) - accuracy(fix) >= 300
        }
    }

    /// The expected vehicle the rider moves with: they left the stop (or are
    /// moving) and the vehicle is right next to them, itself away from the stop.
    static func coMovingVehicle(
        _ fix: Fix, moving: Bool, stop: PresetStopRef, vehicles: [TrackedVehicle], now: Date
    ) -> TrackedVehicle? {
        guard usable(fix), moving || leftStop(fix, stop) else { return nil }
        let reach = baseMatchMeters + (fix.accuracyMeters ?? defaultAccuracyMeters)
        return vehicles
            .filter { $0.hasValidLocation && $0.hasFreshPosition(now: now, maxAgeSeconds: vehicleMaxAgeSeconds) }
            .map { ($0, distanceMeters(fix.lat, fix.lon, $0.lat, $0.lon)) }
            .filter { $0.1 <= reach }
            .filter { stop.lat == 0 || distanceMeters($0.0.lat, $0.0.lon, stop.lat, stop.lon) >= 40 }
            .firstMin { $0.1 }?.0
    }
}

/// Evidence that the rider is on one particular vehicle: it keeps turning up
/// next to them on newer fixes while they cover real ground.
struct CoMovement: Sendable {
    let hitsNeeded: Int
    let travelMeters: Double
    private var tripId: String?
    private var firstFix: Fix?
    private var lastFixMs = Int.min
    private var hits = 0

    init(hitsNeeded: Int, travelMeters: Double) {
        self.hitsNeeded = hitsNeeded
        self.travelMeters = travelMeters
    }

    /// Counts a sighting; true once the ride is proven.
    mutating func hit(_ tripId: String, _ fix: Fix) -> Bool {
        guard fix.timeMs > lastFixMs else { return false }
        lastFixMs = fix.timeMs
        guard tripId == self.tripId, let start = firstFix else {
            self.tripId = tripId
            firstFix = fix
            hits = 1
            return hitsNeeded <= 1 && travelMeters <= 0
        }
        hits += 1
        let travelled = distanceMeters(start.lat, start.lon, fix.lat, fix.lon)
        return hits >= hitsNeeded && travelled >= max(travelMeters, BoardingDetector.errorSpan(start, fix))
    }

    /// A fix without the vehicle next to the rider breaks the run.
    mutating func reset() {
        tripId = nil
        firstFix = nil
        hits = 0
    }

    /// Also forgets the last fix counted.
    mutating func clear() {
        reset()
        lastFixMs = .min
    }
}

/// Live departures from the stop the rider waits at, kept for a while after the
/// plan drops them: a late bus still pulling in is the one people get on.
struct RecentDepartures: Sendable {
    private let keepSeconds: Int
    private var stopId: String?
    private var trips: [BranchStep] = []

    init(keepSeconds: Int = 10 * 60) { self.keepSeconds = keepSeconds }

    /// Remembers the live ones of `steps` and returns them together with the
    /// ones the plan dropped, soonest first. Another stop starts afresh.
    mutating func watch(stopId: String, steps: [BranchStep], now: Date, ignored: Set<String>) -> [BranchStep] {
        if self.stopId != stopId {
            trips = []
            self.stopId = stopId
        }
        for step in steps where step.live {
            if let index = trips.firstIndex(where: { $0.tripId == step.tripId }) { trips[index] = step } else { trips.append(step) }
        }
        trips.removeAll { now.epochSeconds - $0.departure.epochSeconds > keepSeconds || ignored.contains($0.tripId) }
        return (steps + trips).distinct { $0.tripId }.sorted { $0.departure.epochSeconds }
    }

    mutating func clear() {
        trips = []
        stopId = nil
    }
}
