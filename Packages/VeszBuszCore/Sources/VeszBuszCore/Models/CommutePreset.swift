import Foundation

/// A saved recurring journey ("rutin"), drawn by hand as a tree: the same first
/// stop can lead to different transfers and different end stops.
///
/// Several `allowedRoutes` on a leg mean any of them will do; several `next`
/// legs mean a real branch with a different outcome.
public struct CommutePreset: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Always the root legs' board stop.
    public var startStop: PresetStopRef
    public var legs: [PresetLeg]
    public var sortOrder: Int = 0
    /// Epoch milliseconds.
    public var updatedAt: Int = Date().epochMs

    /// Every distinct board stop: one departure lookup each.
    public var boardStopIds: [String] {
        RoutineMatching.allLegs(self).map(\.boardStop.stopId).distinct { $0 }
    }

    /// The leaves of the tree.
    public var endStops: [PresetStopRef] {
        RoutineMatching.allLegs(self).filter(\.next.isEmpty).map(\.alightStop).distinct { $0.stopId }
    }

    public var isComplete: Bool {
        func valid(_ leg: PresetLeg) -> Bool {
            !leg.boardStop.stopId.isBlank && !leg.alightStop.stopId.isBlank
                && leg.boardStop.stopId != leg.alightStop.stopId
                && !leg.allowedRoutes.isEmpty && leg.next.allSatisfy(valid)
        }
        return !name.isBlank && !legs.isEmpty && legs.allSatisfy(valid)
    }
}

/// One ride: board here, take any of these routes, get off there.
public struct PresetLeg: Hashable, Sendable, Identifiable, Codable {
    public var id: String
    public var boardStop: PresetStopRef
    public var alightStop: PresetStopRef
    public var allowedRoutes: [PresetRouteRef]
    public var next: [PresetLeg] = []
}

/// A stop as stored inside a routine, so the routine renders offline.
public struct PresetStopRef: Hashable, Sendable, Codable {
    public var stopId: String
    public var name: String
    public var lat: Double = 0
    public var lon: Double = 0

    public init(stopId: String, name: String, lat: Double = 0, lon: Double = 0) {
        self.stopId = stopId
        self.name = name
        self.lat = lat
        self.lon = lon
    }

    public var hasCoordinates: Bool { lat != 0 && lon != 0 }
}

/// An acceptable route on a leg. The id is the match key, the short name the
/// fallback. Matching is exact: 7 and 7E are different routes.
public struct PresetRouteRef: Hashable, Sendable, Codable {
    public var shortName: String
    public var routeId: String? = nil
    public var color: String? = nil

    public init(shortName: String, routeId: String? = nil, color: String? = nil) {
        self.shortName = shortName
        self.routeId = routeId
        self.color = color
    }

    public func matches(routeId other: String, shortName otherName: String) -> Bool {
        if let id = routeId?.nonBlank, !other.isBlank { return id == other }
        return shortName.trimmed.equalsIgnoringCase(otherName.trimmed)
    }

    public func matches(_ arrival: StopArrival) -> Bool {
        matches(routeId: arrival.routeId, shortName: arrival.routeShortName)
    }
}
