import Foundation

/// One ride while the routine is being edited.
public struct RideDraft: Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var board: PresetStopRef
    public var routes: [PresetRouteRef]
    public var alight: PresetStopRef?
    /// The stop before it changed, so this alight may not be on the line any more.
    public var alightNeedsCheck = false

    public init(id: UUID = UUID(), board: PresetStopRef, routes: [PresetRouteRef], alight: PresetStopRef? = nil, alightNeedsCheck: Bool = false) {
        self.id = id
        self.board = board
        self.routes = routes
        self.alight = alight
        self.alightNeedsCheck = alightNeedsCheck
    }

    public var isComplete: Bool { !routes.isEmpty && alight != nil && alight?.stopId != board.stopId }

    func isSameStep(as other: RideDraft) -> Bool {
        board.stopId == other.board.stopId && alight?.stopId == other.alight?.stopId
            && Set(routes.map(\.key)) == Set(other.routes.map(\.key))
    }

    func reboarded(at stop: PresetStopRef) -> RideDraft {
        var out = self
        out.board = stop
        guard board.stopId != stop.stopId else { return out }
        out.alight = alight?.stopId == stop.stopId ? nil : alight
        out.alightNeedsCheck = out.alight != nil
        return out
    }

    fileprivate var copy: RideDraft {
        var out = self
        out.id = UUID()
        return out
    }
}

/// One full way from the start to a destination.
public struct WayDraft: Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var rides: [RideDraft]

    public var destination: PresetStopRef? { rides.last?.alight }

    func isSame(as other: WayDraft) -> Bool { rides.count == other.rides.count && starts(with: other) }

    func starts(with other: WayDraft) -> Bool {
        rides.count >= other.rides.count && zip(rides, other.rides).allSatisfy { $0.isSameStep(as: $1) }
    }
}

/// Where another way can split off: after the rides in `prefix`.
public struct ForkPoint: Hashable, Sendable {
    public var stop: PresetStopRef
    public var prefix: [RideDraft]
}

extension PresetRouteRef {
    public var key: String { routeId ?? shortName }
}

extension Sequence<PresetRouteRef> {
    public var displayOrdered: [PresetRouteRef] {
        stableSorted { a, b in
            let x = Int(a.shortName.prefix { $0.isNumber }) ?? .max, y = Int(b.shortName.prefix { $0.isNumber }) ?? .max
            if x != y { return x < y }
            let p = a.shortName.uppercased(), q = b.shortName.uppercased()
            return p == q ? nil : p < q
        }
    }
}

/// A routine while it is being put together, as the list of its full ways.
/// Saving merges the ways into a tree.
public struct RoutineDraft: Hashable, Sendable {
    public var id: String?
    public var name = ""
    public private(set) var start: PresetStopRef?
    public internal(set) var ways: [WayDraft] = []

    public init() {}

    public init(_ preset: CommutePreset) {
        id = preset.id
        name = preset.name
        start = preset.startStop
        ways = PresetTree.flatten(preset.legs).map { path in
            WayDraft(rides: path.map { RideDraft(board: $0.boardStop, routes: $0.routes, alight: $0.alightStop) })
        }
    }

    public var preset: CommutePreset? {
        guard problem == nil, let start else { return nil }
        let specs = ways.filter { !$0.rides.isEmpty }.map { way in
            way.rides.compactMap { ride in ride.alight.map { LegSpec(boardStop: ride.board, alightStop: $0, routes: ride.routes) } }
        }
        return CommutePreset(id: id ?? UUID().uuidString.lowercased(), name: name.trimmed, startStop: start, legs: PresetTree.build(specs))
    }

    // MARK: Editing

    public mutating func setStart(_ stop: PresetStopRef) {
        start = stop
        for index in ways.indices where !ways[index].rides.isEmpty {
            ways[index].rides[0] = ways[index].rides[0].reboarded(at: stop)
        }
    }

    public mutating func append(_ ride: RideDraft, to way: WayDraft.ID) {
        guard let index = index(way) else { return }
        ways[index].rides.append(ride)
    }

    public mutating func addWay(after prefix: [RideDraft], _ ride: RideDraft) {
        ways.append(WayDraft(rides: prefix.map(\.copy) + [ride]))
    }

    /// The next ride follows a changed alight stop if it left from there.
    public mutating func replace(_ ride: RideDraft, in way: WayDraft.ID) {
        guard let w = index(way), let r = ways[w].rides.firstIndex(where: { $0.id == ride.id }) else { return }
        let old = ways[w].rides[r]
        ways[w].rides[r] = ride
        if let alight = ride.alight, alight.stopId != old.alight?.stopId, let next = ways[w].rides[safe: r + 1],
           next.board.stopId == old.alight?.stopId {
            ways[w].rides[r + 1] = next.reboarded(at: alight)
        }
    }

    public mutating func insert(_ ride: RideDraft, before following: RideDraft.ID, in way: WayDraft.ID) {
        guard let w = index(way), let r = ways[w].rides.firstIndex(where: { $0.id == following }) else { return }
        if let alight = ride.alight { ways[w].rides[r] = ways[w].rides[r].reboarded(at: alight) }
        ways[w].rides.insert(ride, at: r)
    }

    public mutating func removeRide(_ ride: RideDraft.ID, from way: WayDraft.ID) {
        guard let w = index(way), let r = ways[w].rides.firstIndex(where: { $0.id == ride }) else { return }
        let removed = ways[w].rides.remove(at: r)
        if ways[w].rides.isEmpty {
            ways.remove(at: w)
        } else if r < ways[w].rides.count {
            ways[w].rides[r] = ways[w].rides[r].reboarded(at: removed.board)
        }
    }

    public mutating func removeWay(_ way: WayDraft.ID) { ways.removeAll { $0.id == way } }

    public mutating func duplicateWay(_ way: WayDraft.ID) {
        guard let index = index(way) else { return }
        ways.insert(WayDraft(rides: ways[index].rides.map(\.copy)), at: index + 1)
    }

    public mutating func markChecked(_ ride: RideDraft) {
        for w in ways.indices {
            for r in ways[w].rides.indices where ways[w].rides[r].id == ride.id && ways[w].rides[r].isSameStep(as: ride) {
                ways[w].rides[r].alightNeedsCheck = false
            }
        }
    }

    private func index(_ way: WayDraft.ID) -> Int? { ways.firstIndex { $0.id == way } }

    // MARK: Checking

    /// Every distinct place where a new way can leave the existing ones, the start first.
    public var forkPoints: [ForkPoint] {
        guard let start else { return [] }
        var out = [ForkPoint(stop: start, prefix: [])]
        for way in ways {
            for count in way.rides.indices.dropFirst() {
                let prefix = Array(way.rides.prefix(count))
                guard prefix.allSatisfy(\.isComplete), let stop = prefix.last?.alight else { break }
                let known = out.contains { $0.prefix.count == count && zip($0.prefix, prefix).allSatisfy { $0.isSameStep(as: $1) } }
                if !known { out.append(ForkPoint(stop: stop, prefix: prefix)) }
            }
        }
        return out
    }

    public func issue(of way: WayDraft) -> String? {
        let rides = way.rides
        if rides.isEmpty { return "Még nincs benne járat." }
        if rides.contains(where: { $0.routes.isEmpty }) { return "Egy szakaszhoz nincs járat kiválasztva." }
        if rides.contains(where: { $0.alight == nil }) { return "Egy szakaszhoz nincs leszállás kiválasztva." }
        if rides.contains(where: { $0.alight?.stopId == $0.board.stopId }) { return "Egy szakasz ugyanoda érkezik, ahonnan indul." }
        if let longer = ways.firstIndex(where: { $0.id != way.id && $0.rides.count > rides.count && $0.starts(with: way) }) {
            return "Ez \(Wording.article(longer + 1)) \(longer + 1). út eleje. Egészítsd ki, vagy töröld."
        }
        let own = index(way.id) ?? ways.count
        if let twin = ways.prefix(own).firstIndex(where: { $0.isSame(as: way) }) {
            return "Ugyanaz, mint \(Wording.article(twin + 1)) \(twin + 1). út. Módosítsd, vagy töröld."
        }
        return nil
    }

    /// Why it can't be saved yet.
    public var problem: String? {
        if name.isBlank { return "Adj nevet a rutinnak." }
        if start == nil { return "Válassz indulási megállót." }
        if ways.isEmpty { return "Add hozzá az első járatot." }
        for (index, way) in ways.enumerated() {
            if let issue = issue(of: way) { return ways.count == 1 ? issue : "\(index + 1). út: \(issue)" }
        }
        return nil
    }
}

// MARK: - Choices

/// A stop the chosen lines call at after the board stop.
public struct AlightOption: Hashable, Sendable, Identifiable {
    public var stop: PresetStopRef
    public var routes: [String]
    public var servedByAll: Bool
    public var id: String { stop.stopId }
}

/// The stops ahead in one direction.
public struct AlightSection: Hashable, Sendable, Identifiable {
    public var title: String
    public var options: [AlightOption]
    public var id: String { title }

    struct Run: Sendable {
        var route: String
        var headsign: String
        var stops: [PresetStopRef]
    }

    static func build(_ board: PresetStopRef, _ runs: [Run]) -> [AlightSection] {
        var directions: [String] = [], grouped: [String: [Run]] = [:]
        for run in runs {
            let title = run.headsign.trimmed
            if grouped[title] == nil { directions.append(title) }
            grouped[title, default: []].append(run)
        }
        return directions.compactMap { title in
            let group = grouped[title] ?? []
            var order: [PresetStopRef] = [], serving: [String: [String]] = [:]
            let boardName = StopMatching.normalizedName(board.name)
            for run in group {
                guard let at = run.stops.firstIndex(where: { StopMatching.isSameStopId($0.stopId, board.stopId) })
                    ?? run.stops.firstIndex(where: { StopMatching.isSameStop($0, board) }) else { continue }
                // Some lines call twice in a row at stops of one name: their terminus, then round the corner.
                let ahead = run.stops.dropFirst(at + 1).drop { !boardName.isEmpty && StopMatching.normalizedName($0.name) == boardName }
                for stop in ahead {
                    if serving[stop.stopId] == nil { order.append(stop) }
                    if serving[stop.stopId]?.contains(run.route) != true { serving[stop.stopId, default: []].append(run.route) }
                }
            }
            let all = Set(group.map(\.route))
            let options = order.map { stop in
                let routes = serving[stop.stopId] ?? []
                return AlightOption(stop: stop, routes: routes, servedByAll: all.isSubset(of: routes))
            }
            return options.isEmpty ? nil : AlightSection(title: title.ifBlank("Megállók"), options: options)
        }
    }
}

/// Lines and stops to choose from while editing a routine.
public actor RoutineChoices {
    private let source: any PresetDataSource
    private let stops: StopRepository
    private let vehicles: VehicleRepository
    private var departures: [String: [StopArrival]] = [:]
    private var trips: [String: [PresetStopRef]] = [:]
    private var patterns: [String: [RouteStopPattern]] = [:]

    init(source: any PresetDataSource, stops: StopRepository, vehicles: VehicleRepository) {
        self.source = source
        self.stops = stops
        self.vehicles = vehicles
    }

    public func locate(_ stop: PresetStopRef) async -> PresetStopRef {
        guard !stop.hasCoordinates, let known = await stops.stop(stop.stopId) else { return stop }
        return PresetStopRef(stopId: stop.stopId, name: stop.name.ifBlank(known.name), lat: known.lat, lon: known.lon)
    }

    /// Lines at a stop: from the stop list, plus whatever leaves in three hours.
    public func routes(at stop: PresetStopRef) async -> [PresetRouteRef] {
        let known = await stops.stop(stop.stopId)
        let listed = (known?.routeShortNames ?? []).enumerated().map { index, name in
            PresetRouteRef(shortName: name, routeId: known?.routeIds[safe: index], color: known?.routeColors[safe: index])
        }
        let leaving = await arrivals(stop).map {
            PresetRouteRef(shortName: $0.routeShortName, routeId: $0.routeId.nonBlank, color: $0.routeColor)
        }
        return (listed + leaving).filter { !$0.shortName.isBlank }.distinct(by: \.key).displayOrdered
    }

    public func alights(from board: PresetStopRef, on routes: [PresetRouteRef]) async -> [AlightSection] {
        let leaving = await arrivals(board)
        let sample = Array(
            leaving.filter { departure in routes.contains { $0.key == departure.routeId || $0.shortName == departure.routeShortName } }
                .distinct { [$0.routeId.ifBlank($0.routeShortName), $0.headsign.trimmed] }
                .prefix(12)
        )
        // Lines with nothing leaving soon: the stops of the line itself.
        let idle = routes.filter { route in
            route.routeId?.hasPrefix("BKK_") == true
                && !sample.contains { $0.routeId == route.key || $0.routeShortName == route.shortName }
        }
        let live = await concurrentMap(sample) { departure in
            AlightSection.Run(route: departure.routeShortName, headsign: departure.headsign, stops: await self.stops(of: departure))
        }
        let whole = await concurrentMap(idle) { route in
            await self.patterns(of: route.key).map { pattern in
                AlightSection.Run(route: route.shortName, headsign: pattern.headsign, stops: pattern.stops.map(PresetStopRef.init))
            }
        }
        return AlightSection.build(board, live + whole.flatMap { $0 })
    }

    private func arrivals(_ stop: PresetStopRef) async -> [StopArrival] {
        if let known = departures[stop.stopId] { return known }
        let found = (try? await source.arrivals(at: stop, minutesAhead: 180, force: false)) ?? []
        if !found.isEmpty { departures[stop.stopId] = found }
        return found
    }

    private func stops(of departure: StopArrival) async -> [PresetStopRef] {
        let key = "\(departure.tripId)|\(departure.stopId ?? "")"
        if let known = trips[key] { return known }
        let times = (try? await source.tripStopTimes(tripId: departure.tripId, departureAt: departure.effectiveArrival, force: false)) ?? []
        // Coaches that leave a city only let people on there. What is before the stop itself does not matter.
        let board = times.firstIndex { $0.stopId == departure.stopId } ?? times.count
        let found = times.enumerated().filter { $0 <= board || $1.dropOffAllowed != false }
            .map { PresetStopRef(stopId: $1.stopId, name: $1.name, lat: $1.lat, lon: $1.lon) }
        if !found.isEmpty { trips[key] = found }
        return found
    }

    private func patterns(of routeId: String) async -> [RouteStopPattern] {
        if let known = patterns[routeId] { return known }
        let found = (try? await vehicles.line(routeId).patterns) ?? []
        if !found.isEmpty { patterns[routeId] = found }
        return found
    }
}

extension PresetStopRef {
    public init(_ stop: TransitStop) { self.init(stopId: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon) }
}

extension AppCore {
    /// The same departures the plan is made from, so the list and the plan agree.
    public func routineDepartures(at stop: PresetStopRef, force: Bool = false) async throws -> [StopArrival] {
        if isScheduledV2StopId(stop.stopId) { return try await stops.board(stop.stopId, force: force).arrivals }
        return try await AppPresetSource(stops: stops, vehicles: vehicles).arrivals(at: stop, minutesAhead: 60, force: force)
    }

    /// The first of them for each way the routine can start, by the id of its first leg.
    public func firstDepartures(for preset: CommutePreset, among arrivals: [StopArrival], now: Date = Date()) async -> [String: StopArrival] {
        await AppPresetSource(stops: stops, vehicles: vehicles).firstDepartures(for: preset, among: arrivals, now: now)
    }

    public func routineChoices() -> RoutineChoices {
        RoutineChoices(source: AppPresetSource(stops: stops, vehicles: vehicles), stops: stops, vehicles: vehicles)
    }
}
