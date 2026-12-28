import Foundation

/// One ride as the editor collects it, before the tree exists.
public struct LegSpec: Hashable, Sendable, Codable {
    public var boardStop: PresetStopRef
    public var alightStop: PresetStopRef
    public var routes: [PresetRouteRef]
}

/// Turns the editor's straight chains into the stored tree and back. Chains
/// that start the same way (same stops, same routes) share that prefix, so a
/// shared stop is looked up once.
public enum PresetTree {
    public static func build(_ branches: [[LegSpec]]) -> [PresetLeg] {
        merge(branches.filter { !$0.isEmpty }.map { $0[...] }, prefix: "l")
    }

    public static func flatten(_ legs: [PresetLeg]) -> [[LegSpec]] {
        var out: [[LegSpec]] = []
        func walk(_ leg: PresetLeg, _ prefix: [LegSpec]) {
            let path = prefix + [LegSpec(boardStop: leg.boardStop, alightStop: leg.alightStop, routes: leg.allowedRoutes)]
            if leg.next.isEmpty { out.append(path) } else { leg.next.forEach { walk($0, path) } }
        }
        legs.forEach { walk($0, []) }
        return out
    }

    private struct Key: Hashable {
        let board: String, alight: String, routes: Set<String>

        init(_ leg: LegSpec) {
            board = leg.boardStop.stopId
            alight = leg.alightStop.stopId
            routes = Set(leg.routes.map { $0.routeId ?? $0.shortName })
        }
    }

    private static func merge(_ paths: [ArraySlice<LegSpec>], prefix: String) -> [PresetLeg] {
        // Keep the order the branches were drawn in.
        var order: [Key] = []
        var groups: [Key: [ArraySlice<LegSpec>]] = [:]
        for path in paths {
            guard let head = path.first else { continue }
            let key = Key(head)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(path)
        }
        return order.enumerated().compactMap { index, key in
            guard let group = groups[key], let head = group.first?.first else { return nil }
            let id = "\(prefix)\(index)"
            return PresetLeg(
                id: id,
                boardStop: head.boardStop,
                alightStop: head.alightStop,
                allowedRoutes: head.routes,
                next: merge(group.map { $0.dropFirst() }.filter { !$0.isEmpty }, prefix: "\(id)_")
            )
        }
    }
}
