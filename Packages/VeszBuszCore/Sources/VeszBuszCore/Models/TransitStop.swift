import Foundation

public struct TransitStop: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var code: String? = nil
    public var lat: Double
    public var lon: Double
    public var direction: String? = nil
    public var wheelchairAccessible: Bool = false
    public var routeIds: [String] = []
    public var routeShortNames: [String] = []
    public var routeColors: [String] = []
    /// 0 = stop, 1 = station, 2 = entrance.
    public var locationType: Int = 0
    public var customName: String? = nil

    public init(
        id: String,
        name: String,
        code: String? = nil,
        lat: Double,
        lon: Double,
        direction: String? = nil,
        wheelchairAccessible: Bool = false,
        routeIds: [String] = [],
        routeShortNames: [String] = [],
        routeColors: [String] = [],
        locationType: Int = 0,
        customName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.code = code
        self.lat = lat
        self.lon = lon
        self.direction = direction
        self.wheelchairAccessible = wheelchairAccessible
        self.routeIds = routeIds
        self.routeShortNames = routeShortNames
        self.routeColors = routeColors
        self.locationType = locationType
        self.customName = customName
    }

    /// The rider's own name for the stop, or the stop name with its code.
    public var displayName: String {
        customName ?? code.map { "\(name) (\($0))" } ?? name
    }

    public var hasCoordinates: Bool { isValidCoordinate(lat, lon) }

    public func distance(to other: TransitStop) -> Double { distanceMeters(lat, lon, other.lat, other.lon) }

    public func distance(fromLat lat: Double, lon: Double) -> Double { distanceMeters(self.lat, self.lon, lat, lon) }
}

/// FUTÁR's direction field is sometimes a bare angle, which says nothing to a rider.
private func isRawAngle(_ text: String) -> Bool { text.matches("^-?\\d+(\\.\\d+)?$") }

public func sanitizeStopDirection(_ direction: String?) -> String? {
    guard let text = direction?.trimmed.nonBlank, !isRawAngle(text) else { return nil }
    return text
}

public func formatStopDirectionText(_ direction: String?, maxParts: Int = 2) -> String? {
    direction?
        .split(separator: ",")
        .map { String($0).trimmed }
        .filter { !$0.isEmpty && !isRawAngle($0) }
        .prefix(maxParts)
        .joined(separator: ", ")
        .restoringPlus
        .nonBlank
}

/// Where most of the vehicles go, the most frequent first and at most three; between equals the one that comes sooner.
public func rankedHeadings(_ headsigns: [String]) -> [String] {
    // The Christmas tram is marked "Széll Kálmán tér M ❆", and goes the same way as the others.
    let headsigns = headsigns.map { name in
        String(name.unicodeScalars.filter { $0.properties.generalCategory != .otherSymbol }).trimmed.withoutDepotMark.nonBlank ?? name
    }
    let counts = Dictionary(headsigns.map { ($0, 1) }, uniquingKeysWith: +)
    return headsigns.distinct { $0 }.enumerated()
        .sorted { (-counts[$0.element]!, $0.offset) < (-counts[$1.element]!, $1.offset) }
        .prefix(3).map(\.element)
}

/// "Újbuda-központ M · Móricz Zsigmond körtér M felé". Names have commas and slashes of their own.
public func headingText(_ headings: [String]?) -> String? {
    guard let headings, !headings.isEmpty else { return nil }
    // The metro's M and the last word stay with the name in front of them when the line breaks.
    return (headings.joined(separator: " · ") + "\u{A0}felé").replacingOccurrences(of: " M(?![\\p{L}\\p{N}])", with: "\u{A0}M", options: .regularExpression)
}

extension Character {
    /// Plain, tight or heavy.
    var isSnowflake: Bool { unicodeScalars.contains { (0x2744...0x2746).contains($0.value) } }
}

extension String {
    /// Where a headsign like "Örs vezér tere M+H ► Gödöllő" ends.
    public var headsignEnd: String { components(separatedBy: "►").last?.withoutCoolMark.withoutDepotMark.nonBlank ?? self }

    /// The last trams say "KOCSISZÍNBE  Nagykőrösi út / Határ út": to the depot, but where they stop is what follows.
    var withoutDepotMark: String {
        guard let mark = range(of: "KOCSISZÍNBE ", options: .anchored), let end = String(self[mark.upperBound...]).nonBlank else { return self }
        return end.trimmed
    }

    /// BKK may write a snowflake, one of three kinds, after the destination of an air-conditioned vehicle: "Újbuda-központ M ❄".
    /// It is no part of the name, and the directions are compared by name.
    var hasCoolMark: Bool { contains(where: \.isSnowflake) }
    var withoutCoolMark: String { filter { !$0.isSnowflake }.trimmed }

    /// What it calls at on the way, if it says so.
    public var headsignVia: String? {
        let parts = components(separatedBy: "►").map(\.trimmed).filter { !$0.isEmpty }
        return parts.count > 1 ? parts.dropLast().joined(separator: ", ") : nil
    }

    /// Stop lists, line descriptions and directions lose the plus of "Örs vezér tere M+H".
    var restoringPlus: String { replacingOccurrences(of: " M H(?![\\p{L}\\p{N}])", with: " M+H", options: .regularExpression) }
}

/// Rural stops outside Budapest: timetable only, from the national GTFS feed.
public func isScheduledV2StopId(_ stopId: String) -> Bool { stopId.hasPrefix("hkir_") }
