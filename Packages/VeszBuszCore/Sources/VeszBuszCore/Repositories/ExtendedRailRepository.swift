import Foundation

/// What only the extended source can tell: on-board services, trains FUTÁR does
/// not list, and the stretch of a trip abroad. Everything is cached, and nothing
/// ever waits on it: a failure is a nil.
public actor ExtendedRailRepository {
    private struct Timed<T: Sendable>: Sendable {
        var value: T
        var atMs: Int
    }

    public struct CachedServices: Codable, Sendable {
        public var atMs: Int
        var services: [RailService]
    }

    let client: ExtendedRailClient
    private let store: any KeyValueStore
    private let nowMs: @Sendable () -> Int

    /// FUTÁR's badge colours per line, so a line looks the same from both sources.
    private(set) var lineColors: [String: LineColors] = [:]
    private var live: Timed<[RailVehicle]>?
    private var liveTask: Task<[RailVehicle]?, Never>?
    private var trips: [String: Timed<RailTrip>] = [:]
    private var services: [String: CachedServices]?
    /// Numbers without a live trip here, and when that was.
    private var missing: [String: Int] = [:]
    /// This source's number of a FUTÁR train, by FUTÁR's number.
    private var numbers: [String: String] = [:]
    /// Source trips of tracked FUTÁR trains, by FUTÁR trip id.
    private var extensionTrips: [String: RailTrip] = [:]
    /// FUTÁR trips there was nothing to add to, and when that was.
    private var unextended: [String: Int] = [:]

    // Stop departures: Volán coaches and HÉV.
    private var routeTrips: [String: Timed<[String]>] = [:]
    private var coachServices: [String: Timed<[TrainService]>] = [:]
    private var hevLines: Timed<[String: [TrainService]]>?
    private var failed: [String: Int] = [:]

    private static let storeKey = "extended_rail_services"
    private static let liveTtlMs = 30_000
    private static let tripTtlMs = 10_000
    private static let servicesTtlMs = 48 * 3_600_000
    private static let retryMs = 5 * 60_000
    private static let batchSize = 20
    private static let area = "swLat: 45.0, swLon: 14.0, neLat: 49.6, neLon: 25.0"

    init(client: ExtendedRailClient, store: any KeyValueStore, nowMs: @escaping @Sendable () -> Int = { Date().epochMs }) {
        self.client = client
        self.store = store
        self.nowMs = nowMs
    }

    public var isEnabled: Bool { get async { await client.isEnabled } }

    func learn(_ colors: [String: LineColors]) { lineColors.merge(colors) { $1 } }

    // MARK: Live trains

    /// Every train the source reports live, at most half a minute old.
    func liveTrains() async -> [RailVehicle]? {
        if let live, nowMs() - live.atMs < Self.liveTtlMs { return live.value }
        if let liveTask { return await liveTask.value }
        let client = client
        let query = "{ vehiclePositions(\(Self.area), modes: [RAIL]) { "
            + "vehicleId lat lon heading speed lastUpdated vehicleModel uicCode "
            + "stopRelationship { status stop { gtfsId name } } nextStop { stop { name } } "
            + "trip { gtfsId tripShortName tripHeadsign serviceDate route { longName color textColor } } } }"
        let task = Task { await client.list(query, field: "vehiclePositions", of: RailVehicle.self) }
        liveTask = task
        let list = await task.value
        liveTask = nil
        if let list { live = Timed(value: list, atMs: nowMs()) }
        return list
    }

    public func activeTrains(now: Date) async -> [ActiveTrain]? {
        await liveTrains()?
            .compactMap { RailMapper.activeTrain($0, now: now, known: lineColors) }
            .distinct { $0.vehicle.tripId }
    }

    /// The live trip of a train number. With a vehicle id the vehicle decides
    /// first, as FUTÁR's number can carry an extra digit.
    func findLive(_ trainNumber: String, vehicleId: String? = nil) async -> RailVehicle? {
        guard let live = await liveTrains() else { return nil }
        func number(_ vehicle: RailVehicle) -> String? { TrainNumbers.fromName(vehicle.trip?.tripShortName) }
        if let vehicleId, let match = live.first(where: { RailMapper.vehicleId($0) == vehicleId }),
           TrainNumbers.sameTrain(trainNumber, number(match)) { return match }
        return live.first { number($0) == trainNumber }
    }

    /// The number this source knows each FUTÁR train by, keyed by FUTÁR's.
    public func sourceNumbers(_ trains: [ActiveTrain]) async -> [String: String] {
        let now = nowMs(), enabled = await isEnabled
        var result: [String: String] = [:]
        var open: [(String, String)] = []
        for train in trains {
            guard let number = train.trainNumber else { continue }
            if let known = numbers[number] {
                result[number] = known
            } else if !enabled || (missing[number] ?? 0) + Self.retryMs > now {
                result[number] = number
            } else {
                open.append((number, train.vehicle.vehicleId))
            }
        }
        if open.isEmpty { return result }
        let byVehicle = Dictionary((await liveTrains() ?? []).map { (RailMapper.vehicleId($0), $0) }) { $1 }
        for (number, vehicleId) in open {
            let source = TrainNumbers.fromName(byVehicle[vehicleId]?.trip?.tripShortName)
            if let source, TrainNumbers.sameTrain(number, source) { numbers[number] = source }
            result[number] = numbers[number] ?? number
        }
        return result
    }

    // MARK: Services

    /// On-board services by train number, looked up in batches.
    public func services(for trainNumbers: [String]) async -> [String: [TrainService]] {
        guard await isEnabled, !trainNumbers.isEmpty else { return [:] }
        let now = nowMs(), cache = loadServices()
        var result: [String: [TrainService]] = [:]
        var wanted: [String] = []
        for number in trainNumbers.distinct(by: { $0 }) {
            if let cached = cache[number], now - cached.atMs < Self.servicesTtlMs {
                result[number] = RailMapper.services(cached.services)
            } else if (missing[number] ?? 0) + Self.retryMs <= now {
                wanted.append(number)
            }
        }
        guard !wanted.isEmpty, let live = await liveTrains() else { return result }
        let byNumber = Dictionary(live.compactMap { vehicle in
            TrainNumbers.fromName(vehicle.trip?.tripShortName).map { ($0, vehicle) }
        }) { $1 }
        var refs: [(number: String, id: String, date: String)] = []
        for number in wanted {
            let trip = byNumber[number]?.trip
            if let id = trip?.gtfsId, let date = RailMapper.compactDate(trip?.serviceDate) {
                refs.append((number, id, date))
            } else {
                missing[number] = now
            }
        }
        for batch in chunks(refs, Self.batchSize) {
            guard let trips = await fetchServices(batch.map { ($0.id, $0.date) }) else { break }
            var fetched: [String: CachedServices] = [:]
            for (index, ref) in batch.enumerated() {
                guard let trip = trips[index] else { continue }
                fetched[ref.number] = CachedServices(atMs: now, services: trip.infoServices ?? [])
                result[ref.number] = RailMapper.services(trip.infoServices)
            }
            storeServices(fetched)
        }
        return result
    }

    private func fetchServices(_ refs: [(id: String, date: String)]) async -> [Int: RailTrip]? {
        let query = refs.enumerated().map { index, ref in
            "t\(index): trip(id: \(ExtendedRailClient.quote(ref.id)), serviceDay: \(ExtendedRailClient.quote(ref.date))) "
                + "{ \(ExtendedRailClient.servicesFields) }"
        }.joined(separator: " ")
        guard let data = await client.query("{ \(query) }", as: RailTrip.self) else { return nil }
        return Dictionary(uniqueKeysWithValues: refs.indices.compactMap { i in data["t\(i)"].map { (i, $0) } })
    }

    private func loadServices() -> [String: CachedServices] {
        if let services { return services }
        let stored = store.data(Self.storeKey).flatMap { try? JSONDecoder().decode([String: CachedServices].self, from: $0) }
        services = stored ?? [:]
        return services ?? [:]
    }

    private func storeServices(_ entries: [String: CachedServices]) {
        guard !entries.isEmpty else { return }
        let cutoff = nowMs() - Self.servicesTtlMs
        let cache = loadServices().merging(entries) { $1 }.filter { $0.value.atMs >= cutoff }
        services = cache
        store.set(Self.storeKey, try? JSONEncoder().encode(cache))
    }

    // MARK: Trips

    /// Stops with times, services, alerts, live position and shape.
    func trip(_ id: String, date: String, fresh: Bool = false) async -> RailTrip? { try? await loadTrip(id, date: date, fresh: fresh) }

    private func loadTrip(_ id: String, date: String, fresh: Bool = false) async throws -> RailTrip? {
        let key = "\(id)@\(date)"
        if !fresh, let cached = trips[key], nowMs() - cached.atMs < Self.tripTtlMs { return cached.value }
        let query = "{ trip(id: \(ExtendedRailClient.quote(id)), serviceDay: \(ExtendedRailClient.quote(date))) { "
            + "gtfsId tripShortName tripHeadsign route { longName color textColor } \(ExtendedRailClient.servicesFields) "
            + "serviceDescriptions(language: \"hu\") alerts { alertHeaderText alertDescriptionText } "
            + "vehiclePositions { vehicleId lat lon heading speed lastUpdated vehicleModel uicCode "
            + "stopRelationship { status stop { gtfsId name } } } tripGeometry { points } "
            + "stoptimesForDate(serviceDate: \(ExtendedRailClient.quote(RailMapper.dashedDate(date)))) { "
            + "stop { gtfsId name lat lon platformCode } scheduledArrival realtimeArrival "
            + "scheduledDeparture realtimeDeparture realtime serviceDay } } }"
        guard let trip = try await client.ask(query, as: RailTrip.self)?["trip"] else { return nil }
        if trips.count >= 40 { trips = [:] }
        trips[key] = Timed(value: trip, atMs: nowMs())
        if let list = trip.infoServices, let number = TrainNumbers.fromName(trip.tripShortName) {
            storeServices([number: CachedServices(atMs: nowMs(), services: list)])
        }
        return trip
    }

    public func journey(_ tripId: String, previous: OnboardJourney?) async throws -> OnboardJourney {
        guard let (id, date) = SecondaryTripId.parse(tripId) else { throw APIError.rejected("Ismeretlen járat.") }
        guard let trip = try await loadTrip(id, date: date) else { throw APIError.rejected("A vonat adatai most nem érhetők el.") }
        guard let journey = RailMapper.journey(trip, tripId: tripId, previous: previous, now: Date(epochMs: nowMs()), known: lineColors)
        else { throw APIError.rejected("Nincs élő adat erről a vonatról.") }
        return journey
    }

    /// A FUTÁR train with its stretch abroad. A refresh this source misses keeps
    /// the stops it gave before.
    public func extend(_ journey: OnboardJourney, previous: OnboardJourney?) async -> OnboardJourney {
        let tripId = journey.tripId
        guard await isEnabled, journey.route.isTrain, let number = TrainNumbers.fromBkkTripId(tripId) else { return journey }
        // The same train has the same id every day.
        let key = "\(tripId)@\(journey.stops.first.map { Budapest.serviceDate($0.scheduledDeparture) } ?? "")"
        let extended = previous?.stops.contains(where: \.isExtension) ?? false
        if !extended && (unextended[key] ?? 0) + Self.retryMs > nowMs() { return journey }
        let live = await findLive(number, vehicleId: journey.vehicle.vehicleId)?.trip
        var source: RailTrip?
        if let id = live?.gtfsId, let date = RailMapper.compactDate(live?.serviceDate) { source = await trip(id, date: date) }
        if let source {
            if extensionTrips.count >= 40 { extensionTrips = [:] }
            extensionTrips[key] = source
        } else {
            // The last answer still has the stops; its position is too old.
            source = extensionTrips[key]
            source?.vehiclePositions = []
        }
        let result = source.flatMap { RailMapper.extend(journey, with: $0, previous: previous, now: Date(epochMs: nowMs())) }
        unextended[key] = result == nil ? nowMs() : nil
        return result ?? journey
    }

    // MARK: Stop departures

    public struct Departure: Hashable, Sendable {
        public var tripId: String
        public var trip: RegionalTrip
        /// "20261006"
        public var serviceDate: String

        public init(tripId: String, trip: RegionalTrip, serviceDate: String) {
            self.tripId = tripId
            self.trip = trip
            self.serviceDate = serviceDate
        }

        public var coachKey: String? {
            if case .coach(_, let base) = trip { return "\(base)@\(serviceDate)" }
            return nil
        }
    }

    /// Services of Volán coaches and HÉV trains by FUTÁR trip id.
    public func services(for departures: [Departure]) async -> [String: [TrainService]] {
        guard await isEnabled, !departures.isEmpty else { return [:] }
        var result: [String: [TrainService]] = [:]
        let hev = departures.compactMap { departure -> (String, String)? in
            if case .hev(let line) = departure.trip { return (departure.tripId, line) }
            return nil
        }
        if !hev.isEmpty {
            let lines = await hevServices(Set(hev.map(\.1)))
            for (tripId, line) in hev { result[tripId] = lines[line] }
        }
        let coaches = departures.filter { $0.coachKey != nil }
        if !coaches.isEmpty { result.merge(await services(coaches: coaches)) { $1 } }
        return result
    }

    private func waits(_ key: String) -> Bool { (failed[key] ?? 0) + Self.retryMs > nowMs() }

    /// From the HÉV trains running now; a line with none keeps what it had.
    private func hevServices(_ lines: Set<String>) async -> [String: [TrainService]] {
        let known = hevLines?.value ?? [:]
        if let hevLines, nowMs() - hevLines.atMs < 12 * 3_600_000, lines.isSubset(of: known.keys) { return known }
        if waits("hev") { return known }
        let query = "{ vehiclePositions(\(Self.area), modes: [SUBURBAN_RAILWAY]) { "
            + "trip { route { longName } \(ExtendedRailClient.servicesFields) } } }"
        guard let vehicles = await client.list(query, field: "vehiclePositions", of: RailVehicle.self) else {
            failed["hev"] = nowMs()
            return known
        }
        var merged = known
        for trip in vehicles.compactMap(\.trip) {
            let services = RailMapper.services(trip.infoServices)
            if let line = trip.route?.longName?.trimmed.nonBlank, !services.isEmpty { merged[line] = services }
        }
        hevLines = Timed(value: merged, atMs: nowMs())
        failed["hev"] = lines.isSubset(of: merged.keys) ? nil : nowMs()
        return merged
    }

    /// A coach has a source trip per calendar variant; asked on its service day,
    /// only the one running that day lists services.
    private func services(coaches: [Departure]) async -> [String: [TrainService]] {
        var result: [String: [TrainService]] = [:]
        var open: [Departure] = []
        for departure in coaches {
            guard let key = departure.coachKey else { continue }
            // Short-lived: services follow the vehicle, which can change during the day.
            if let cached = coachServices[key], nowMs() - cached.atMs < 30 * 60_000 {
                if !cached.value.isEmpty { result[departure.tripId] = cached.value }
            } else if !waits(key) {
                open.append(departure)
            }
        }
        if open.isEmpty { return result }
        let names = Set(open.compactMap { departure -> String? in
            if case .coach(let name, _) = departure.trip { return name }
            return nil
        })
        let routes = await tripIds(ofRoutes: names)
        var asks: [(departure: Departure, id: String)] = []
        for departure in open {
            guard case .coach(let name, _) = departure.trip, let ids = routes[name], let key = departure.coachKey else { continue }
            let variants = departure.trip.variants(ids)
            // Not in the source: no need to ask again for a while.
            if variants.isEmpty { coachServices[key] = Timed(value: [], atMs: nowMs()) }
            asks += variants.map { (departure, $0) }
        }
        var answered = Set<Departure>()
        for batch in chunks(asks, Self.batchSize) {
            guard let trips = await fetchServices(batch.map { ($0.id, $0.departure.serviceDate) }) else {
                for ask in batch { if let key = ask.departure.coachKey { failed[key] = nowMs() } }
                continue
            }
            for (index, ask) in batch.enumerated() {
                answered.insert(ask.departure)
                let services = RailMapper.services(trips[index]?.infoServices)
                if !services.isEmpty { result[ask.departure.tripId] = services }
            }
        }
        if coachServices.count > 2_000 { coachServices = [:] }
        for departure in answered {
            guard let key = departure.coachKey, !waits(key) else { continue }
            coachServices[key] = Timed(value: result[departure.tripId] ?? [], atMs: nowMs())
        }
        return result
    }

    private func tripIds(ofRoutes names: Set<String>) async -> [String: [String]] {
        var result: [String: [String]] = [:]
        var open: [String] = []
        for name in names {
            if let cached = routeTrips[name], nowMs() - cached.atMs < 12 * 3_600_000 {
                result[name] = cached.value
            } else if !waits("route:\(name)") {
                open.append(name)
            }
        }
        for batch in chunks(open, 10) {
            let query = batch.enumerated().map { index, name in
                "r\(index): routes(name: \(ExtendedRailClient.quote(name))) { shortName mode trips { gtfsId } }"
            }.joined(separator: " ")
            guard let data = await client.query("{ \(query) }", as: [Lenient<RailRouteTrips>].self) else {
                for name in batch { failed["route:\(name)"] = nowMs() }
                continue
            }
            for (index, name) in batch.enumerated() {
                // The search also finds longer numbers ("7220" for "722").
                let ids = (data["r\(index)"] ?? []).compactMap(\.value)
                    .filter { $0.mode == "COACH" && $0.shortName?.trimmed == name }
                    .flatMap { $0.trips?.compactMap(\.gtfsId) ?? [] }
                routeTrips[name] = Timed(value: ids, atMs: nowMs())
                result[name] = ids
            }
        }
        return result
    }

    private func chunks<T>(_ items: [T], _ size: Int) -> [[T]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }
}
