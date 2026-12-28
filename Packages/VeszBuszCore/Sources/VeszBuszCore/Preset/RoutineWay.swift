import Foundation

/// What the list of routines shows of each.
public enum RoutineListStyle: String, Codable, Sendable, CaseIterable {
    /// Every way it can go.
    case allWays
    /// Only the one to take now.
    case bestWay
}

/// One full way through a routine, as a row of the list shows it.
public struct RoutineWay: Hashable, Sendable {
    /// Lines of one colour that do equally well for a ride. They share a badge.
    public struct Lines: Hashable, Sendable {
        public var names: [String]
        public var color: String

        /// "7/7E", or "7/8E/108E +7" where a whole street of buses will do.
        public func label(limit: Int = 4) -> String {
            guard names.count > limit else { return names.joined(separator: "/") }
            return "\(names.prefix(limit - 1).joined(separator: "/")) +\(names.count - limit + 1)"
        }
    }

    public var rides: [[Lines]]
    public var destination: String
    /// The legs it can start with, whose departures are its own.
    public var firstLegs: [String]

    public init(rides: [[Lines]], destination: String, firstLegs: [String] = []) {
        self.rides = rides
        self.destination = destination
        self.firstLegs = firstLegs
    }

    /// "47 vagy 49, majd M4": for VoiceOver.
    public var spoken: String {
        rides.map { $0.flatMap(\.names).joined(separator: " vagy ") }.joined(separator: ", majd ")
    }
}

extension BranchResult {
    /// As the list shows a way.
    public var rides: [[RoutineWay.Lines]] {
        steps.map { [RoutineWay.Lines(names: [$0.routeShortName], color: RouteColors.hex($0.routeShortName, api: $0.routeColor))] }
    }
}

extension CommutePreset {
    /// In the order they were drawn. Two that differ only in where one changes would look the same: they are one here.
    public var ways: [RoutineWay] {
        var out: [RoutineWay] = []
        for leg in legs {
            for path in PresetTree.flatten([leg]) {
                let way = RoutineWay(rides: path.map { Self.lines($0.routes) }, destination: path[path.count - 1].alightStop.name, firstLegs: [leg.id])
                if let same = out.firstIndex(where: { $0.rides == way.rides && Self.withoutSigns($0.destination) == Self.withoutSigns(way.destination) }) {
                    if !out[same].firstLegs.contains(leg.id) { out[same].firstLegs.append(leg.id) }
                } else {
                    out.append(way)
                }
            }
        }
        return out
    }

    /// Where every way ends, nil when they lead to different places.
    public var commonDestination: String? {
        let ends = ways.map(\.destination)
        return ends.distinct(by: Self.withoutSigns).count == 1 ? ends.first : nil
    }

    /// The tram stops at "Kálvin tér M", the metro under it at "Kálvin tér".
    private static func withoutSigns(_ name: String) -> String {
        [" M+H", " M", " H"].first(where: name.hasSuffix).map { String(name.dropLast($0.count)) } ?? name
    }

    private static func lines(_ routes: [PresetRouteRef]) -> [RoutineWay.Lines] {
        routes.distinct(by: \.key).displayOrdered.reduce(into: []) { groups, route in
            let color = RouteColors.hex(route.shortName, api: route.color).uppercased()
            if let index = groups.firstIndex(where: { $0.color == color }) {
                groups[index].names.append(route.shortName)
            } else {
                groups.append(RoutineWay.Lines(names: [route.shortName], color: color))
            }
        }
    }
}
