import Foundation

/// One fixed stop pattern of a route, in calling order.
public struct RouteStopPattern: Hashable, Sendable {
    public var headsign: String
    public var stops: [TransitStop]
    /// "0" or "1"; "[multidirection]" for the metro.
    public var direction: String = ""
}

/// Another line calling at a stop.
public struct TransferLine: Hashable, Sendable {
    public var shortName: String
    public var color: String
    /// `RouteOrder`: the metro first.
    public var rank = 5
}

public struct RouteLineSource: Hashable, Sendable {
    public var route: TransitRoute
    public var patterns: [RouteStopPattern]
    public var transfersByStop: [String: [TransferLine]]

    public mutating func add(_ transfers: [String: [TransferLine]]) {
        for (stop, lines) in transfers { transfersByStop[stop, default: []] += lines.filter { $0.shortName != route.shortName } }
    }
}

/// A stop place with the platform used in each direction; either may be
/// missing where a direction skips the place.
public struct RouteLineRow: Hashable, Sendable {
    public var name: String
    public var forward: TransitStop?
    public var backward: TransitStop?
    public var transfers: [TransferLine]
    public var isTerminus: Bool
    /// One platform serves both directions here.
    public var isShared = false
}

public struct RouteLineLayout: Hashable, Sendable {
    public var route: TransitRoute
    public var forwardHeadsign: String
    public var backwardHeadsign: String?
    public var rows: [RouteLineRow]

    public init(route: TransitRoute, forwardHeadsign: String, backwardHeadsign: String? = nil, rows: [RouteLineRow]) {
        self.route = route
        self.forwardHeadsign = forwardHeadsign
        self.backwardHeadsign = backwardHeadsign
        self.rows = rows
    }

    /// `swapped` flips which direction reads top to bottom.
    public init?(source: RouteLineSource, swapped: Bool) {
        let mains = Self.mainPatterns(source.patterns)
        guard let forward = swapped && mains.count == 2 ? mains.last : mains.first else { return nil }
        let backward = mains.count == 2 ? (swapped ? mains[0] : mains[1]) : nil
        let pairs: [(TransitStop?, TransitStop?)] = if let backward {
            Self.pairStops(forward: forward.stops, backward: backward.stops)
        } else {
            forward.stops.map { ($0, nil) }
        }
        let rows = pairs.enumerated().map { index, pair in
            let (aStop, bStop) = pair
            // One platform for both ways (a metro terminus) is shown once, on
            // the side that departs from here: the way back at the far end.
            let shared = aStop != nil && aStop?.id == bStop?.id
            let a = shared && index == pairs.lastIndex ? nil : aStop
            let back = shared && a != nil ? nil : bStop
            let transfers = [a, back].compactMap { $0 }
                .flatMap { source.transfersByStop[$0.id] ?? [] }
                .distinct { $0.shortName }
                // Each side of the road came in its own order.
                .sorted { "\($0.rank)" + RouteOrder.naturalKey($0.shortName) }
            // From a daytime bus nobody changes to a night one, nor the other way round.
            let night = RouteColors.isNight(source.route.shortName)
            let useful = transfers.filter { RouteColors.isNight($0.shortName) == night }
            return RouteLineRow(
                name: (a ?? back)?.name ?? "",
                forward: a,
                backward: back,
                transfers: useful + transfers.filter { !useful.contains($0) },
                isTerminus: index == 0 || index == pairs.lastIndex,
                isShared: shared
            )
        }
        self.init(
            route: source.route,
            forwardHeadsign: forward.headsign.ifBlank(forward.stops.last?.name ?? ""),
            backwardHeadsign: backward.map { $0.headsign.ifBlank($0.stops.last?.name ?? "") },
            rows: rows
        )
    }

    /// The stops of the direction that reads top to bottom.
    public var forwardRows: [RouteLineRow] {
        var own = rows.filter { $0.forward != nil || $0.isShared }
        for index in own.indices { own[index].isTerminus = index == 0 || index == own.lastIndex }
        return own
    }

    /// The longest variant of each direction. Routes whose variants share one
    /// direction id fall back to the longest one heading somewhere else.
    public static func mainPatterns(_ patterns: [RouteStopPattern]) -> [RouteStopPattern] {
        guard let first = patterns.firstMax(by: { $0.stops.count }) else { return [] }
        let byDirection = Dictionary(grouping: patterns, by: \.direction)
        if byDirection.count >= 2 {
            return byDirection.keys.sorted().prefix(2).compactMap { key in
                byDirection[key]?.firstMax { $0.stops.count }
            }
        }
        let second = patterns
            .filter { plainName($0.headsign) != plainName(first.headsign) }
            .firstMax { $0.stops.count }
        return [first, second].compactMap { $0 }
    }

    /// Lays both directions side by side, matching stops of the same name by a
    /// longest common subsequence, so a one-way stop gets its own row instead
    /// of shifting every pair after it.
    public static func pairStops(forward: [TransitStop], backward: [TransitStop]) -> [(TransitStop?, TransitStop?)] {
        let b = Array(backward.reversed())
        let aNames = forward.map { plainName($0.name) }
        let bNames = b.map { plainName($0.name) }
        let n = aNames.count, m = bNames.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = aNames[i] == bNames[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var rows: [(TransitStop?, TransitStop?)] = []
        var i = 0, j = 0
        while i < n && j < m {
            if aNames[i] == bNames[j] {
                rows.append((forward[i], b[j]))
                i += 1
                j += 1
            } else if lcs[i + 1][j] >= lcs[i][j + 1] {
                rows.append((forward[i], nil))
                i += 1
            } else {
                rows.append((nil, b[j]))
                j += 1
            }
        }
        rows += forward[i...].map { ($0, nil) }
        rows += b[j...].map { (nil, $0) }
        return rows
    }

    private static func plainName(_ name: String) -> String { name.trimmed.lowercased() }
}
