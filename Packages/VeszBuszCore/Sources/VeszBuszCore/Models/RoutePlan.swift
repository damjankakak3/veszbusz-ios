import Foundation

public struct RoutePlan: Hashable, Sendable {
    public var origin: GeoPt
    public var destination: RouteDestination
    public var generatedAt: Date
    public var itineraries: [PlannedItinerary]
}

public struct RouteDestination: Hashable, Sendable {
    public var stopId: String
    public var stopName: String
    public var lat: Double?
    public var lon: Double?
}

public struct PlannedItinerary: Hashable, Sendable, Identifiable {
    public var id: String
    public var durationSeconds: Int
    public var transitSeconds: Int
    public var walkSeconds: Int
    public var waitSeconds: Int
    public var walkMeters: Int
    public var transfers: Int
    public var startTime: Date
    public var endTime: Date
    public var summary: String
    public var alertCount: Int
    public var alertSummaries: [String]
    public var legs: [PlannedLeg]

    public var transitLegs: [PlannedLeg] { legs.filter(\.isTransit) }

    /// The legs worth a line of their own: walks in a row count as one, and a
    /// few steps on the platform not at all.
    public func shownLegs(minWalkMeters: Int = 20) -> [PlannedLeg] {
        var merged: [PlannedLeg] = []
        for leg in legs {
            guard !leg.isTransit, let last = merged.last, !last.isTransit else {
                merged.append(leg)
                continue
            }
            merged[merged.count - 1].durationSeconds += leg.durationSeconds
            merged[merged.count - 1].distanceMeters = (last.distanceMeters ?? 0) + (leg.distanceMeters ?? 0)
            merged[merged.count - 1].arrival = leg.arrival
            merged[merged.count - 1].to = leg.to
        }
        return merged.filter { $0.isTransit || ($0.distanceMeters ?? 0) >= minWalkMeters }
    }
}

public struct PlannedLeg: Hashable, Sendable {
    public var mode: String
    public var isTransit: Bool
    public var routeId: String?
    public var tripId: String?
    public var routeShortName: String?
    public var routeColor: String?
    public var routeTextColor: String?
    public var routeDescription: String?
    public var headsign: String?
    public var from: PlannedStopPoint
    public var to: PlannedStopPoint
    public var departure: Date
    public var arrival: Date
    public var durationSeconds: Int
    public var stopCount: Int
    public var intermediateStops: [PlannedStopPoint]
    public var geometryPoints: String?
    public var alertIds: [String]
    public var distanceMeters: Int? = nil
}

public struct PlannedStopPoint: Hashable, Sendable {
    public var stopId: String
    public var name: String
    public var lat: Double
    public var lon: Double
}
