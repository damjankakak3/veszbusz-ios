import Foundation

/// A line as it leaves one stop, in one of its directions.
public struct StopLine: Hashable, Sendable {
    public var routeId: String
    public var name: String
    /// As `StopArrival.way`.
    public var way: String
    /// Where most of its vehicles go.
    public var heading: String

    public init(routeId: String, name: String, way: String, heading: String) {
        self.routeId = routeId
        self.name = name
        self.way = way
        self.heading = heading
    }

    /// Those that turn back sooner go the same way. A replacement bus has a route of its own, but the name and the terminus of the line;
    /// outside Budapest there is no more than these either.
    public func includes(_ arrival: StopArrival) -> Bool {
        !routeId.isEmpty && arrival.routeId == routeId && arrival.way == way || arrival.routeShortName == name && arrival.headsign.headsignEnd == heading
    }
}

extension StopArrival {
    /// FUTÁR's number for the direction; the timetable outside Budapest has none, there it is the terminus.
    public var way: String { directionId ?? headsign.headsignEnd }
}

extension [StopArrival] {
    /// All of them when no line is chosen.
    public func only(_ lines: [StopLine]) -> [StopArrival] {
        lines.isEmpty ? self : filter { arrival in lines.contains { $0.includes(arrival) } }
    }

    /// The lines among them, those that end at the stop left out.
    func lines(at name: String?) -> [StopLine] {
        let directions = Dictionary(grouping: self) { [$0.routeId, $0.routeShortName, $0.way] }
        return directions.values.compactMap { calls in
            rankedHeadings(calls.map(\.headsign.headsignEnd).filter { $0 != name && !$0.isBlank }).first.map {
                StopLine(routeId: calls[0].routeId, name: calls[0].routeShortName, way: calls[0].way, heading: $0)
            }
        }.inOrder
    }
}

extension [StopLine] {
    /// 5, 7, 7E, 107: as people look for them, each name and terminus once, the first of them.
    var inOrder: [StopLine] {
        distinct { [$0.name, $0.heading] }.sorted {
            let names = $0.name.compare($1.name, options: .numeric)
            return names == .orderedSame ? ($0.way, $0.routeId) < ($1.way, $1.routeId) : names == .orderedAscending
        }
    }
}
