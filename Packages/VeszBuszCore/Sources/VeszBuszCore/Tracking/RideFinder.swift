import Foundation

/// Finds the ride the phone is on, or the stop it stands at.
public struct RideFinder: Sendable {
    public enum Ride: Sendable {
        case found(TrackedVehicle)
        case timetable(TimetableRideCandidate)
        case pick([TrackedVehicle], note: String)
        case pickTimetable([TimetableRideCandidate])
        case nothing
    }

    public enum Stop: Hashable, Sendable {
        case found(TransitStop)
        case pick([TransitStop])
        case nothing
    }

    private static let maxAutoAccuracy = 15.0
    private static let goodAccuracy = 25.0
    /// Farther than this it cannot be the vehicle under the phone, even with
    /// an old position and a weak GPS signal.
    private static let maxPickMeters = 1_000.0

    let stops: StopRepository
    let vehicles: VehicleRepository

    /// The latest usable fix, or the latest at all.
    public static func latest(_ fixes: [Fix]) -> Fix? {
        (fixes.filter { ($0.accuracyMeters ?? .infinity) <= goodAccuracy }.nonEmpty ?? fixes).max { $0.timeMs < $1.timeMs }
    }

    public static func mostAccurate(_ fixes: [Fix]) -> Fix? {
        fixes.min { ($0.accuracyMeters ?? .infinity) < ($1.accuracyMeters ?? .infinity) }
    }

    /// Heading over the trace, nil while the phone has hardly moved.
    static func bearing(_ fixes: [Fix]) -> Double? {
        let good = fixes.filter { ($0.accuracyMeters ?? .infinity) <= goodAccuracy }.sorted { $0.timeMs < $1.timeMs }
        guard let first = good.first, let last = good.last,
              distanceMeters(first.lat, first.lon, last.lat, last.lon) >= 12 else { return nil }
        return bearingDegrees(first.lat, first.lon, last.lat, last.lon)
    }

    static func isTrackable(_ vehicle: TrackedVehicle) -> Bool {
        vehicle.routeType != .metro && !vehicle.routeShortName.uppercased().matches("^M\\d+[A-Z]?$")
            && !vehicle.routeId.uppercased().contains("OPM")
    }

    /// - Parameters:
    ///   - heading: The phone's own course, for when the trace is too short.
    ///   - moreFixes: Collects a longer trace, asked for only when no live vehicle fits.
    public func ride(
        _ fixes: [Fix], heading: Double? = nil, now: Date = Date(), moreFixes: @Sendable () async -> [Fix]
    ) async throws -> Ride {
        guard let here = Self.latest(fixes) else { return .nothing }
        let samples = fixes.sorted { $0.timeMs < $1.timeMs }.suffix(20).map {
            OnboardPositionSample(
                lat: $0.lat, lon: $0.lon, timestamp: $0.timeMs / 1000, accuracyMeters: $0.accuracyMeters, speedMetersPerSecond: $0.speedMps
            )
        }
        var found = (try? await vehicles.onboard(samples)) ?? []
        if found.isEmpty { found = try await vehicles.vehicles(near: GeoPt(lat: here.lat, lon: here.lon), radius: 200) }
        let allowed = found.filter(Self.isTrackable)

        let accuracy = here.accuracyMeters ?? .infinity
        let bearing = Self.bearing(fixes) ?? heading
        let candidates = VehicleMatching.rank(
            allowed, lat: here.lat, lon: here.lon, accuracyMeters: accuracy, bearing: bearing, now: now,
            maxAgeSeconds: 180, maxDistanceMeters: 100
        )
        let decision = VehicleMatching.decide(candidates, accuracyMeters: accuracy, maxAutoSelectAccuracyMeters: Self.maxAutoAccuracy)
        if let vehicle = decision.autoSelected, bearing != nil { return .found(vehicle) }

        if candidates.isEmpty {
            let trace = await fixes + moreFixes()
            switch TimetableRideMatcher.decide(await vehicles.timetableRides(trace, stops: stops, now: now)) {
            case .start(let ride): return .timetable(ride)
            case .ask(let rides): return .pickTimetable(rides)
            case .none: break
            }
            let nearby = allowed
                .filter { !$0.tripId.isEmpty && $0.distance(fromLat: here.lat, lon: here.lon) <= Self.maxPickMeters }
                .sorted { $0.distance(fromLat: here.lat, lon: here.lon) }
            // Even a single one is for the rider to confirm.
            return nearby.isEmpty ? .nothing : .pick(nearby, note: "Nincs pontos egyezés, válaszd ki a járművet a listából.")
        }
        // The only vehicle around: nothing to choose from.
        if candidates.count == 1 { return .found(candidates[0].vehicle) }
        let note = if accuracy > Self.maxAutoAccuracy {
            accuracy.isFinite
                ? "Gyenge a GPS-jel (\(accuracy.roundedInt) m), válaszd ki a járművet a listából."
                : "Gyenge a GPS-jel, válaszd ki a járművet a listából."
        } else if bearing == nil {
            "Álló helyzetben nem látszik, melyik jármű az. Válaszd ki a listából."
        } else {
            "Több jármű is szóba jöhet. Válaszd ki a listából."
        }
        return .pick(candidates.map(\.vehicle), note: note)
    }

    public func stop(_ fix: Fix) async throws -> Stop {
        let here = GeoPt(lat: fix.lat, lon: fix.lon)
        // A poor position says little about which stop is the nearest.
        let farthest = Self.isWeak(fix) ? (fix.accuracyMeters ?? 0).clamped(to: 350...1_000).roundedInt : 350
        let all = try await stops.nearby(here, radius: farthest)
        for radius in Self.isWeak(fix) ? [farthest] : [50, 100, 200] {
            let near = Array(all.filter { $0.distance(fromLat: fix.lat, lon: fix.lon) <= Double(radius) }.prefix(20))
            if !near.isEmpty { return Self.choose(near, fix) }
        }
        return all.isEmpty ? .nothing : Self.choose(Array(all.prefix(20)), fix)
    }

    /// Too vague to tell which stop the rider stands at.
    public static func isWeak(_ fix: Fix) -> Bool { (fix.accuracyMeters ?? 0) > 100 }

    static func choose(_ stops: [TransitStop], _ fix: Fix) -> Stop {
        if isWeak(fix) { return .pick(Array(stops.prefix(8))) }
        let distances = stops.map { $0.distance(fromLat: fix.lat, lon: fix.lon) }
        let nearest = distances.min() ?? 0
        if distances.count(where: { $0 <= nearest + 50 }) >= 3 { return .pick(Array(stops.prefix(8))) }
        let radius = (fix.accuracyMeters ?? 50).clamped(to: 10...50)
        let within = zip(stops, distances).filter { $1 <= radius }.map(\.0)
        switch within.count {
        case 1: return .found(within[0])
        case 2...: return .pick(Array(within.prefix(8)))
        default: return stops.count == 1 ? .found(stops[0]) : .pick(Array(stops.prefix(5)))
        }
    }
}

extension AppCore {
    public var finder: RideFinder { RideFinder(stops: stops, vehicles: vehicles) }

    /// Starts following what the rider got on. False while a routine runs.
    @discardableResult
    public func follow(_ vehicle: TrackedVehicle) async throws -> Bool {
        guard !routine.isUnderway else { return false }
        guard !vehicle.tripId.isEmpty else { throw APIError.rejected("Ennek a járműnek most nincs járata.") }
        let journey = try await vehicles.journey(tripId: vehicle.tripId, vehicleId: vehicle.vehicleId, requireVehicle: true, previous: nil)
        guard !routine.isUnderway else { return false }
        if routine.isActive { routine.stop() }
        ride.start(journey)
        await ride.recordBoarding(journey)
        return true
    }

    @discardableResult
    public func follow(_ candidate: TimetableRideCandidate, now: Date = Date()) async throws -> Bool {
        if let live = candidate.liveVehicle { return try await follow(live) }
        guard !routine.isUnderway else { return false }
        var estimator = ScheduleRideEstimator(
            timetable: candidate.timetable, boardIndex: candidate.fit.stopIndex,
            alightIndex: candidate.journey.stops.lastIndex, initialDelaySeconds: candidate.fit.delaySeconds
        )
        estimator.graceSeconds = 180
        var journey = candidate.journey
        journey.currentStopIndex = candidate.fit.stopIndex
        journey = estimator.apply(to: journey, nowMs: now.epochMs)
        if routine.isActive { routine.stop() }
        ride.startSchedule(journey, estimator: estimator, inRoutine: false, takeOverLive: true)
        await ride.recordBoarding(journey)
        return true
    }
}
