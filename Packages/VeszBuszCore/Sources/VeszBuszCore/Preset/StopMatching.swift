import Foundation

/// Decides whether two stop references mean the same place.
///
/// Ids alone are not enough: BKK answers departures for stations while a trip
/// lists platforms, and Volán names the same kerb with its own id. So the same
/// id, the same spot on the map, or the same name when there are no coordinates.
public enum StopMatching {
    private static let sameStopMeters = 150.0

    public static func isSameStop(
        _ idA: String, _ nameA: String, _ latA: Double, _ lonA: Double,
        _ idB: String, _ nameB: String, _ latB: Double, _ lonB: Double
    ) -> Bool {
        if idA == idB || plainId(idA) == plainId(idB) { return true }
        if latA != 0, lonA != 0, latB != 0, lonB != 0 {
            return distanceMeters(latA, lonA, latB, lonB) <= sameStopMeters
        }
        let a = normalizedName(nameA)
        return !a.isEmpty && a == normalizedName(nameB)
    }

    public static func isSameStop(_ a: PresetStopRef, _ b: PresetStopRef) -> Bool {
        isSameStop(a.stopId, a.name, a.lat, a.lon, b.stopId, b.name, b.lat, b.lon)
    }

    /// Equal ids, or a station and the stop under it. Two nearby kerbs with
    /// different ids stay different.
    public static func isSameStopId(_ a: String, _ b: String) -> Bool {
        !a.isBlank && !b.isBlank && (a == b || plainId(a) == plainId(b))
    }

    /// `BKK_CS090963` is the station of `BKK_090963`.
    private static func plainId(_ id: String) -> String {
        guard let separator = id.firstIndex(of: "_") else { return id }
        let rest = id[id.index(after: separator)...]
        return rest.hasPrefix("CS") ? String(id[...separator] + rest.dropFirst(2)) : id
    }

    /// "Budapest, Fő utca" and "Fő utca" are the same kerb: regional
    /// operators put the settlement first.
    public static func normalizedName(_ name: String) -> String {
        name.after(", ", else: name).folded.withoutParentheses.asciiWords.joined(separator: " ")
    }
}

extension TripStopTime {
    public func matches(_ stop: PresetStopRef) -> Bool {
        StopMatching.isSameStop(stopId, name, lat, lon, stop.stopId, stop.name, stop.lat, stop.lon)
    }
}

/// Where and when a ride leaves the rider, before walking to the next platform.
public struct TransferArrival: Hashable, Sendable {
    public var stop: PresetStopRef
    public var at: Date

    public func readyAt(_ boardStop: PresetStopRef) -> Date {
        Date(epoch: at.epochSeconds + Self.walkingSeconds(from: stop, to: boardStop))
    }

    /// Conservative estimate without a pedestrian router: 1.2 m/s, 30% detour
    /// and half a minute to change platforms. Two minutes when unknown.
    public static func walkingSeconds(from: PresetStopRef, to: PresetStopRef) -> Int {
        if StopMatching.isSameStopId(from.stopId, to.stopId) { return 0 }
        func located(_ stop: PresetStopRef) -> Bool { stop.hasCoordinates && isValidCoordinate(stop.lat, stop.lon) }
        guard located(from), located(to) else { return 120 }
        let meters = distanceMeters(from.lat, from.lon, to.lat, to.lon)
        if meters < 10 { return 0 } // two operators' ids for one kerb
        return Int((meters * 1.3 / 1.2 + 30).rounded(.up))
    }
}
