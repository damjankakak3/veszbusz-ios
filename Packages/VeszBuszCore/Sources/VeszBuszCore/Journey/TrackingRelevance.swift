import Foundation

/// Decides whether a tracking session still concerns the rider.
public enum TrackingRelevance {
    public static let nearVehicleMeters = 350.0
    public static let nearDestinationMeters = 350.0
    public static let nearRouteStopMeters = 500.0
    public static let farAwayMeters = 1_200.0
    public static let maxAccuracyMeters = 100.0
    public static let maxVehicleAgeSeconds = 180
    /// How far a train gets each second after its last known position.
    public static let trainMetersPerSecond = 45.0

    public static let foregroundValidationAfterMs = 2 * 60 * 1000
    public static let cacheMs = 3 * 60 * 1000

    public static let baseMaxTrackingMs = 90 * 60 * 1000
    public static let tripEndSlackMs = 30 * 60 * 1000
    public static let absoluteMaxTrackingMs = 8 * 60 * 60 * 1000

    public enum Decision: Sendable {
        /// Plausibly near the vehicle, the destination or the route.
        case relevant
        /// Clearly far from everything on the trip.
        case irrelevant
        /// Can't tell: hold back final steps, but keep the session.
        case unknown
    }

    public struct UserLocation: Hashable, Sendable {
        public var lat: Double
        public var lon: Double
        public var accuracyMeters: Double?
        public var timestampMs: Int
    }

    /// 90 minutes, or the rest of the timetable plus half an hour when that is
    /// longer (a Debrecen train runs three and a half hours), at most 8 hours.
    public static func maxTrackingMs(_ journey: OnboardJourney, now: Date) -> Int {
        guard let end = journey.stops.last?.effectiveArrival else { return baseMaxTrackingMs }
        return (end.epochMs - now.epochMs + tripEndSlackMs).clamped(to: baseMaxTrackingMs...absoluteMaxTrackingMs)
    }

    public static func evaluate(
        _ journey: OnboardJourney,
        user: UserLocation?,
        now: Date,
        maxLocationAgeMs: Int = 30_000
    ) -> Decision {
        guard let user, now.epochMs - user.timestampMs <= maxLocationAgeMs else { return .unknown }
        if let accuracy = user.accuracyMeters, accuracy > maxAccuracyMeters { return .unknown }

        func distance(_ lat: Double, _ lon: Double) -> Double { distanceMeters(user.lat, user.lon, lat, lon) }

        let vehicle = journey.vehicle
        if vehicle.hasValidLocation, vehicle.hasFreshPosition(now: now, maxAgeSeconds: maxVehicleAgeSeconds),
           distance(vehicle.lat, vehicle.lon) <= nearVehicleMeters { return .relevant }

        let destination = journey.destinationStop?.stop
        if let destination, destination.lat != 0, destination.lon != 0,
           distance(destination.lat, destination.lon) <= nearDestinationMeters { return .relevant }

        let ahead = journey.stops.dropFirst((journey.currentStopIndex - 1).atLeast(0))
        for stop in ahead.map(\.stop) where !(stop.lat == 0 && stop.lon == 0) {
            if distance(stop.lat, stop.lon) <= nearRouteStopMeters { return .relevant }
        }

        // Stations of a train are far apart: being on the line counts too.
        if let route = RouteGeometry.build(stops: journey.stops, shape: Polyline.decode(journey.encodedPolyline)), route.usesShape {
            let from = route.stopMeters[safe: (journey.currentStopIndex - 1).atLeast(0)] ?? 0
            let place = route.line.project(GeoPt(lat: user.lat, lon: user.lon), fromSegment: route.line.segment(at: from))
            if place.offsetMeters <= nearVehicleMeters { return .relevant }
        }

        var distances: [Double] = []
        if vehicle.hasValidLocation {
            // The rider moves on with the vehicle while its position gets old.
            let age = vehicle.lastUpdate.map { now.timeIntervalSince($0).clamped(to: 0...Double(maxVehicleAgeSeconds)) }
            let ahead = (age ?? Double(maxVehicleAgeSeconds)) * trainMetersPerSecond
            distances.append((distance(vehicle.lat, vehicle.lon) - ahead).atLeast(0))
        } else if !journey.scheduleOnly {
            return .unknown
        }
        for stop in journey.stops.map(\.stop) where stop.lat != 0 || stop.lon != 0 {
            distances.append(distance(stop.lat, stop.lon))
        }
        guard let nearest = distances.min() else { return .unknown }
        return nearest > farAwayMeters ? .irrelevant : .unknown
    }

    /// Whether the vehicle's data can back a final step: arrival, a missed stop,
    /// an approaching destination.
    public static func isVehicleTrustworthy(_ vehicle: TrackedVehicle, now: Date) -> Bool {
        vehicle.hasValidLocation && !vehicle.stale && !vehicle.deviated && vehicle.status != .canceled
            && vehicle.hasFreshPosition(now: now, maxAgeSeconds: maxVehicleAgeSeconds)
    }
}
