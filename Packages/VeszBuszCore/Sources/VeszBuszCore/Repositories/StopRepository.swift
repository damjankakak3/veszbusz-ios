import Foundation

/// Stops, their departures and what the rider keeps of them.
public final class StopRepository: Sendable {
    /// Stop list older than this is downloaded again.
    private static let staleMs = 12 * 3_600_000
    private static let refreshedKey = "stops_last_refresh_ms"

    private let futar: FutarClient
    private let backend: BackendClient
    public let database: Database
    private let store: any KeyValueStore
    private let snapshots: TimedCache<String, StopSnapshot>
    private let refresh = TimedCache<Int, Bool>(ttlMs: 1)
    private let delays = TimedCache<String, DelayStats?>(ttlMs: 6 * 3_600_000, maxEntries: 60)
    private let later = TimedCache<String, [StopArrival]>(ttlMs: 10 * 60_000, maxEntries: 60)
    private let models = TimedCache<String, [String: VehicleModel]>(ttlMs: 60_000, maxEntries: 60)
    private let archive: BoardArchive
    /// FUTÁR refuses to look farther ahead.
    public static let farthestMinutes = 360
    /// How long something that already has an answer waits for a better one.
    private let patience: Duration

    init(
        futar: FutarClient, backend: BackendClient, database: Database, store: any KeyValueStore, archiveFolder: URL? = nil,
        patience: Duration = .seconds(3)
    ) {
        archive = BoardArchive(folder: archiveFolder)
        self.patience = patience
        self.futar = futar
        self.backend = backend
        self.database = database
        self.store = store
        snapshots = TimedCache(ttlMs: 30_000)
    }

    // MARK: Stops

    private static func isBoardable(_ stop: TransitStop) -> Bool {
        !stop.id.hasPrefix("AREA_") && !(stop.code ?? "").hasPrefix("CS")
    }

    /// Without the downloaded list only the few stops seen so far are on the phone.
    public var hasStopList: Bool { get async { ((try? await database.stopCount) ?? 0) > 1_000 } }

    /// From the downloaded list, or from FUTÁR while there is none.
    public func search(_ query: String) async throws -> [TransitStop] {
        guard !query.isBlank else { return [] }
        let local = try await database.searchStops(query)
        if !local.isEmpty, await hasStopList { return local }
        do {
            let found = try await reported(query)
            return found.isEmpty ? local : found
        } catch where !local.isEmpty && !error.isCancellation {
            return local
        }
    }

    private func reported(_ query: String) async throws -> [TransitStop] {
        let response = try await futar.search(query)
        guard response.isSuccess else { throw APIError.rejected("A kereső most nem érhető el.") }
        guard let references = response.data?.references else { return [] }
        let stops = (response.data?.entry?.stopIds ?? [])
            .compactMap { references.stop($0) }
            .map { Self.enriched($0.domain, references) }
            .filter(Self.isBoardable)
        try await database.save(stops: stops)
        return stops
    }

    /// The downloaded list answers when FUTÁR does not, or takes too long.
    public func nearby(_ point: GeoPt, radius: Int) async throws -> [TransitStop] {
        var found: [TransitStop]?, failure: (any Error)?
        if await hasStopList {
            found = await answer(within: patience) { [self] in try? await reported(near: point, radius: radius) }
            try Task.checkCancellation()
        } else {
            do { found = try await reported(near: point, radius: radius) } catch where !error.isCancellation { failure = error }
        }
        if let found, !found.isEmpty { return found }
        let local = try await database.stops(near: point, radius: radius)
        // "Nothing here" would be a lie when nobody could be asked.
        if local.isEmpty, let failure { throw failure }
        return local
    }

    private func reported(near point: GeoPt, radius: Int) async throws -> [TransitStop] {
        let response = try await futar.stops(near: point, radius: radius)
        guard response.isSuccess else { throw APIError.rejected("A megállók most nem érhetők el.") }
        let stops = (response.data?.list ?? [])
            .map { Self.enriched($0.domain, response.data?.references) }
            .sorted { $0.distance(fromLat: point.lat, lon: point.lon) }
        if !stops.isEmpty { try await database.save(stops: stops) }
        return stops
    }

    /// Only from the phone: FUTÁR has no working endpoint for a single stop.
    public func stop(_ id: String) async -> TransitStop? { try? await database.stop(id) }

    /// Other stops a few steps away, from the phone alone: where a line ends, the next one leaves from another platform.
    public func neighbours(of stop: TransitStop) async -> [TransitStop] {
        guard stop.hasCoordinates else { return [] }
        let found = (try? await database.stops(near: GeoPt(lat: stop.lat, lon: stop.lon), radius: 250)) ?? []
        return Array(found.filter { $0.id != stop.id && Self.isBoardable($0) && !$0.routeShortNames.isEmpty }.prefix(4))
    }

    /// Metro and HÉV by stop: a bus stop's own lines say nothing of the station under it.
    public func railLines(at stops: [TransitStop]) async -> [String: [TransferLine]] {
        var found: [String: [TransferLine]] = [:]
        for stop in stops where stop.hasCoordinates && found[stop.id] == nil {
            let place = StepFreeNotice.plain(stop.name)
            let near = (try? await database.stops(near: GeoPt(lat: stop.lat, lon: stop.lon), radius: 400, limit: 60)) ?? []
            // A bus that stands in for the metro is called M2 too, but shares its stop with other buses.
            found[stop.id] = near.filter { StepFreeNotice.plain($0.name) == place && $0.routeShortNames.allSatisfy { $0.matches("^[MH]\\d$") } }
                .flatMap(\.routeShortNames).distinct { $0 }.sorted()
                .map { TransferLine(shortName: $0, color: RouteColors.hex($0, api: nil), rank: $0.hasPrefix("M") ? 0 : 1) }
        }
        return found
    }

    /// The few nearest stops with lines, for whoever has no favourites yet.
    public func around(_ point: GeoPt) async -> [TransitStop] {
        let found = (try? await nearby(point, radius: 400)) ?? []
        return Array(found.filter { Self.isBoardable($0) && !$0.routeShortNames.isEmpty }.prefix(6))
    }

    /// Downloads the whole stop list when it is missing or half a day old.
    public func refreshStops(force: Bool = false) async {
        _ = try? await refresh.get(0, force: force) { [self] in
            let last: Int = store.value(Self.refreshedKey) ?? 0
            if !force, Date().epochMs - last < Self.staleMs, await hasStopList { return true }
            let stops = try await backend.stops()
            try await database.replaceStops(stops)
            store.setValue(Self.refreshedKey, Date().epochMs)
            return true
        }
    }

    /// Adds the names and colours of the stop's routes, and where they go.
    static func enriched(_ stop: TransitStop, _ references: FutarReferences?) -> TransitStop {
        var copy = stop
        copy.direction = sanitizeStopDirection(stop.direction)
        let routes = stop.routeIds.compactMap { id in
            references?.route(id).flatMap { route in route.riderName.map { (id: id, name: $0, route: route) } }
        }
        guard !routes.isEmpty else { return copy }
        copy.routeIds = routes.map(\.id)
        copy.routeShortNames = routes.map(\.name)
        copy.routeColors = routes.map { RouteColors.hex($0.name, api: $0.route.color).removingPrefix("#") }
        copy.direction = routes
            .flatMap { ($0.route.description ?? "").split(separator: "|").map { String($0).trimmed } }
            .filter { !$0.isEmpty }.distinct { $0 }.prefix(5).joined(separator: ", ").nonBlank ?? copy.direction
        return copy
    }

    // MARK: Which way

    private static let headingsKey = "stop_headings"

    /// What `headings` found earlier, for showing at once.
    public var savedHeadings: [String: [String]] { (store.value(Self.headingsKey) ?? [:]).mapValues(rankedHeadings) }

    /// Where vehicles go from each stop in the next hour, the most frequent first. The stop list only knows
    /// both ends of every line, which reads the same on either side of the road.
    public func headings(_ stops: [TransitStop]) async throws -> [String: [String]] {
        let names = Dictionary(stops.filter { !isScheduledV2StopId($0.id) }.map { ($0.id, $0.name) }) { first, _ in first }
        guard !names.isEmpty else { return [:] }
        var found: [String: [String]] = [:]
        let all = names.keys.sorted()
        for start in stride(from: 0, to: all.count, by: 15) {
            let ids = Array(all[start..<min(start + 15, all.count)])
            let calls = try await calls(at: ids).filter { $0.canceled != true }
            for (id, calls) in Dictionary(grouping: calls, by: { $0.stopId ?? "" }) {
                // A vehicle that ends its trip here is no direction.
                let ends = calls.compactMap { $0.stopHeadsign?.headsignEnd.nonBlank }.filter { $0 != names[id] }
                if names[id] != nil, !ends.isEmpty { found[id] = rankedHeadings(ends) }
            }
        }
        keep(found)
        return found
    }

    private func calls(at ids: [String]) async throws -> [FutarStopTime] {
        let response = try await futar.departures(stopIds: ids, minutesAfter: 60)
        guard response.isSuccess else { throw APIError.rejected("Az irányok most nem érhetők el.") }
        let calls = response.data?.entry?.stopTimes ?? []
        // Cut off: the busy stops among them leave nothing for the others.
        guard calls.count >= FutarClient.mostDepartures, ids.count > 1 else { return calls }
        return try await self.calls(at: Array(ids.prefix(ids.count / 2))) + self.calls(at: Array(ids.dropFirst(ids.count / 2)))
    }

    /// The same without asking, from departures that are here anyway. Nil when they do not tell.
    public func headings(_ stopId: String, from board: DepartureBoard) -> [String]? {
        guard !isScheduledV2StopId(stopId) else { return nil }
        let departures = board.arrivals.isEmpty ? board.later ?? [] : board.arrivals
        let ends = departures.compactMap { $0.headsign.headsignEnd.nonBlank }.filter { $0 != board.stop?.name }
        guard !ends.isEmpty else { return nil }
        let ranked = rankedHeadings(ends)
        keep([stopId: ranked])
        return ranked
    }

    private func keep(_ found: [String: [String]]) {
        let known = savedHeadings
        store.setValue(Self.headingsKey, known.count > 400 ? found : known.merging(found) { $1 })
    }

    /// One look at a stop's departures, for the statistics.
    public func noteViewed(_ stop: TransitStop) async {
        guard !stop.id.isBlank, !stop.name.isBlank else { return }
        _ = try? await database.addHistory(TripHistoryRow(
            type: TripEvent.viewed.rawValue, stopId: stop.id, stopName: stop.name, timestamp: Date().epochMs
        ))
    }

    // MARK: Departures

    /// Departures of the next `minutesAhead` minutes, at most half a minute old.
    public func snapshot(_ stopId: String, minutesAhead: Int = 60, force: Bool = false) async throws -> StopSnapshot {
        // Every screen shares one full-hour answer, cut to size when read.
        let horizon = max(60, minutesAhead)
        let entry = try await snapshots.get("\(stopId)|\(horizon)", force: force) { [self] in
            try await load(stopId, before: 0, after: horizon)
        }
        var snapshot = entry.value.withinWindow(now: Date(), minutesAhead: minutesAhead)
        snapshot.refreshAfterMs = snapshots.remainingMs(entry)
        return snapshot
    }

    public func arrivals(_ stopId: String, minutesAhead: Int = 60, force: Bool = false) async throws -> [StopArrival] {
        try await snapshot(stopId, minutesAhead: minutesAhead, force: force).arrivals
    }

    /// The last cached answer, at most ten minutes old.
    public func cachedSnapshot(_ stopId: String) async -> StopSnapshot? {
        await snapshots.cached("\(stopId)|60", maxAgeMs: 10 * 60_000)?.withinWindow(now: Date(), minutesAhead: 60)
    }

    /// Departures for a screen, from FUTÁR or, outside Budapest, from the timetable.
    public func board(_ stopId: String, minutesAhead: Int = 60, force: Bool = false) async throws -> DepartureBoard {
        let board = try await freshBoard(stopId, minutesAhead: minutesAhead, force: force)
        await archive.save(board, for: stopId)
        return board
    }

    private func freshBoard(_ stopId: String, minutesAhead: Int, force: Bool) async throws -> DepartureBoard {
        guard isScheduledV2StopId(stopId) else {
            var board = await board(stopId, try await snapshot(stopId, minutesAhead: minutesAhead, force: force))
            if board.arrivals.isEmpty { board.later = await firstLater(stopId) }
            return board
        }
        let answer = try await backend.regionalArrivals(stopId)
        guard answer.dataType != .unsupported else { throw APIError.rejected("Ehhez a megállóhoz most nincs menetrend.") }
        var stop = await stop(stopId) ?? TransitStop(id: stopId, name: answer.stopName, lat: 0, lon: 0, locationType: 1)
        stop.name = answer.stopName.ifBlank(stop.name)
        return DepartureBoard(
            stop: stop, arrivals: answer.stopArrivals, isTimetable: true, note: answer.warning, refreshAfterMs: 60_000
        )
    }

    /// What leaves first when the next hour is empty, nil when that is not known.
    private func firstLater(_ stopId: String) async -> [StopArrival]? {
        await answer(within: patience) { [self] in
            try? await later.get(stopId) { [self] in
                Array(try await load(stopId, before: 0, after: Self.farthestMinutes).arrivals.prefix(8))
            }.value
        }
    }

    /// The last departures known, to show something at once: also those from before the app was started.
    public func cachedBoard(_ stopId: String) async -> DepartureBoard? {
        guard let snapshot = await cachedSnapshot(stopId) else { return await archive.board(stopId) }
        var board = await board(stopId, snapshot)
        if board.arrivals.isEmpty { board.later = await later.cached(stopId) }
        return board
    }

    private func board(_ stopId: String, _ snapshot: StopSnapshot) async -> DepartureBoard {
        DepartureBoard(
            stop: await stop(stopId) ?? snapshot.stop, arrivals: snapshot.arrivals, alerts: snapshot.alerts,
            refreshAfterMs: snapshot.refreshAfterMs.atLeast(1_000), loadedAt: snapshot.loadedAt
        )
    }

    /// Departures that have just left too.
    public func recentDepartures(_ stopId: String, minutesBefore: Int, minutesAfter: Int) async throws -> [StopArrival] {
        try await load(stopId, before: minutesBefore, after: minutesAfter, endingToo: true).arrivals
    }

    private func load(_ stopId: String, before: Int, after: Int, endingToo: Bool = false) async throws -> StopSnapshot {
        let response = try await futar.arrivals(stopId: stopId, minutesBefore: before, minutesAfter: after)
        guard response.isSuccess, let entry = response.data?.entry else {
            throw APIError.rejected("A BKK most nem ad indulásokat ehhez a megállóhoz.")
        }
        let references = response.data?.references
        let stop = await stop(stopId)
        // The stop list has fuller names ("1-es villamos" lines, night routes).
        let names = Dictionary(zip(stop?.routeIds ?? [], stop?.routeShortNames ?? [])) { $1 }
        // The 16 goes on from one side of Deák Ferenc tér to the other and ends there: nobody gets on for that.
        // And some only let people off here.
        let calls = (entry.stopTimes ?? []).filter { endingToo || (!$0.ends(at: references?.stop($0.stopId)?.name) && $0.pickupAllowed != false) }
        var arrivals = calls.compactMap { Self.arrival($0, references, names) }
        // A whole square is asked by its own id, while the news name its platforms.
        let ids = Set([stopId] + calls.compactMap(\.stopId)).map { $0.removingPrefix("BKK_") }
        let now = Date(), weekAgo = now.addingTimeInterval(-7 * 86_400)
        // A broken lift further down the line is told on the trip's own page.
        let here = [stop?.name, references?.stop(stopId)?.name].compactMap { $0 }
        let told = (references?.allAlerts ?? []).map(\.domain)
        let elsewhere = here.isEmpty ? [] : Set(told.filter { !StepFreeNotice.concerns($0.summary, stops: here) }.map(\.id))
        let alerts = told.filter { alert in
            !elsewhere.contains(alert.id)
                && (alert.affectedStopIds.isEmpty || alert.affectedStopIds.contains { affected in ids.contains { affected.contains($0) } })
                && (alert.activeFrom.map { $0 >= weekAgo } ?? true) && (alert.activeTo.map { $0 > now } ?? true)
        }.distinct(by: \.id)
        for index in arrivals.indices { arrivals[index].alertIds.removeAll(where: elsewhere.contains) }
        return StopSnapshot(
            arrivals: arrivals.sorted { $0.effectiveArrival }, alerts: alerts,
            stop: references?.stop(stopId).map { Self.enriched($0.domain, references) }
        )
    }

    static func arrival(_ call: FutarStopTime, _ references: FutarReferences?, _ names: [String: String]) -> StopArrival? {
        guard call.canceled != true, let (scheduled, predicted) = call.leaving else { return nil }
        let trip = references?.trip(call.tripId)
        let route = references?.route(trip?.routeId)
        let delay = predicted.map { $0.epochSeconds - scheduled.epochSeconds }
        let routeId = trip?.routeId ?? ""
        let name = route?.displayName ?? routeId
        let headsign = call.stopHeadsign ?? trip?.tripHeadsign ?? ""
        return StopArrival(
            tripId: call.tripId ?? "", stopId: call.stopId, routeId: routeId,
            routeShortName: names[routeId].flatMap { $0.count > name.count ? $0 : nil } ?? name,
            routeColor: route?.hexColor ?? RouteColors.fallback, routeTextColor: route?.hexTextColor ?? "#FFFFFF",
            headsign: headsign.withoutCoolMark, scheduledArrival: scheduled, predictedArrival: predicted,
            delaySeconds: delay, status: ArrivalStatus(delaySeconds: delay), stopSequence: call.stopSequence ?? 0,
            wheelchairAccessible: call.wheelchairAccessible == true, alertIds: call.alertIds ?? [],
            serviceDate: call.serviceDate, bikesAllowed: trip?.bikesAllowed == true,
            firstDoorBoarding: call.requiresFirstDoorBoarding == true, onRequest: call.mayRequireBooking,
            airConditioned: headsign.hasCoolMark ? true : nil, directionId: trip?.directionId
        )
    }

    /// The lines that leave from here today, one for each direction, to choose from.
    public func lines(_ stopId: String) async throws -> [StopLine] {
        if !isScheduledV2StopId(stopId), let day = try? await futar.schedule(stopId: stopId), day.isSuccess, let data = day.data {
            let name = data.references?.stop(stopId)?.name
            // The bus that stands in for a tram has the tram's name, and may have its terminus: then the tram counts.
            let all = data.entry?.schedules ?? [], standsIn = { data.references?.route($0)?.isReplacement == true }
            let lines = (all.filter { !standsIn($0.routeId) } + all.filter { standsIn($0.routeId) }).flatMap { line in
                (line.directions ?? []).compactMap { direction -> StopLine? in
                    // A vehicle that ends its trip here is no direction. A round trip that starts here is.
                    let ends = (direction.stopTimes ?? []).filter { $0.arrivalTime == nil || $0.stopHeadsign?.headsignEnd != name }.compactMap { $0.stopHeadsign?.headsignEnd.nonBlank }
                    guard let routeId = line.routeId, let route = data.references?.route(routeId), let heading = rankedHeadings(ends).first else { return nil }
                    return StopLine(routeId: routeId, name: route.displayName, way: direction.directionId ?? heading, heading: heading)
                }
            }
            if !lines.isEmpty { return lines.inOrder }
        }
        let board = try await board(stopId)
        return (board.arrivals + (board.later ?? [])).lines(at: board.stop?.name)
    }

    /// Vehicle type of the vehicles heading to the stop, by trip.
    public func vehicleModels(_ stopId: String) async throws -> [String: VehicleModel] {
        try await models.get(stopId, force: true) { [futar] in
            let response = try await futar.vehicles(stopId: stopId)
            guard response.isSuccess else { throw APIError.rejected("A járművek most nem érhetők el.") }
            return Dictionary((response.data?.list ?? []).compactMap { vehicle in
                guard let tripId = vehicle.tripId, let model = VehicleModel(vehicle.model) else { return nil }
                return (tripId, model)
            }) { $1 }
        }.value
    }

    /// The last answer, to go with `cachedBoard`. A vehicle keeps its type for the whole trip.
    public func cachedModels(_ stopId: String) async -> [String: VehicleModel] {
        await models.cached(stopId, maxAgeMs: 3_600_000) ?? [:]
    }

    /// The app goes to the background: whatever was seen last is kept now.
    public func keepBoards() async { await archive.write() }

    /// "Usually late" figures; nil means nothing to say, never an error.
    public func delayStats(_ stopId: String) async -> DelayStats? {
        try? await delays.get(stopId) { [backend] in try await backend.delayStats(stopId: stopId) }.value
    }
}

public struct DepartureBoard: Hashable, Sendable, Codable {
    public var stop: TransitStop?
    public var arrivals: [StopArrival]
    public var alerts: [ServiceAlert] = []
    /// Never live, only the timetable.
    public var isTimetable = false
    public var note: String?
    public var refreshAfterMs: Int
    /// The first departures after an empty hour; nil when they are not known.
    public var later: [StopArrival]?
    public var loadedAt = Date()

    /// Everything in an old answer has left meanwhile, which says nothing about now.
    public func isSpent(_ now: Date) -> Bool {
        !arrivals.isEmpty && upcoming(now).isEmpty && now.timeIntervalSince(loadedAt) > 600
    }

    /// What can still be caught: a timetable-only one may be running late.
    public func upcoming(_ now: Date) -> [StopArrival] {
        let soon = arrivals.catchable(now)
        return soon.isEmpty ? (later ?? []).catchable(now) : soon
    }
}

extension StopArrival {
    /// The same trip can call twice at one stop.
    public var rowId: String { "\(tripId)|\(stopSequence)|\(scheduledArrival.epochSeconds)" }
}

extension [StopArrival] {
    /// The lines among them that serve part of their way only when asked.
    public var onRequestLines: [String] { filter { $0.onRequest == true }.map(\.routeShortName).distinct { $0 } }

    public func catchable(_ now: Date) -> [StopArrival] {
        filter { $0.effectiveArrival.timeIntervalSince(now) > ($0.hasPrediction ? -30 : -90) }
    }
}

/// Feeds the routine evaluator from the same departures and trips as the rest
/// of the app.
public struct AppPresetSource: PresetDataSource {
    public let stops: StopRepository
    public let vehicles: VehicleRepository

    public func arrivals(at stop: PresetStopRef, minutesAhead: Int, force: Bool) async throws -> [StopArrival] {
        // A failure is thrown on purpose: "no departures" would be a lie.
        let own = try await stops.arrivals(stop.stopId, minutesAhead: minutesAhead, force: force)
        guard own.isEmpty, stop.hasCoordinates else { return own }
        // Some ids have an empty board while the departures sit at another id
        // a hundred metres away (a HÉV stop under its Volán id).
        let neighbours = ((try? await stops.nearby(GeoPt(lat: stop.lat, lon: stop.lon), radius: 200)) ?? [])
            .filter { $0.id != stop.stopId }
            .prefix(3)
        for neighbour in neighbours {
            if let found = try? await stops.arrivals(neighbour.id, minutesAhead: minutesAhead, force: force), !found.isEmpty {
                return found
            }
        }
        return own
    }

    public func tripStopTimes(tripId: String, departureAt: Date, force: Bool) async throws -> [TripStopTime] {
        try await vehicles.tripStopTimes(tripId, departureAt: departureAt, force: force)
    }
}
