import Foundation

public struct TrainStation: Hashable, Sendable {
    public var stopId: String
    public var name: String
}

/// MÁV trains: all of them in two FUTÁR calls, details per trip, and what the
/// extended source adds. That one only ever adds.
public actor TrainRepository {
    private struct Trip: Sendable {
        var stops: [TrainStopRow]
        var calls: [TrainCallTime]
        var stopNames: [String]
        var vehicleSequence: Int?
        var vehicleStopId: String?
        var approachesStop: Bool
    }

    private static let routesPerRequest = 20

    private let futar: FutarClient
    public let rail: ExtendedRailRepository
    private var discovered: Set<String> = []
    private var discoveryValidUntilMs = 0
    private let trips = TimedCache<String, Trip>(ttlMs: 2 * 60_000, maxEntries: 300)
    private let stations = TimedCache<String, TrainStation?>(ttlMs: 24 * 3_600_000, maxEntries: 100)
    private let stationCalls = TimedCache<String, [String: StationCall]>(ttlMs: 60_000)

    init(futar: FutarClient, rail: ExtendedRailRepository) {
        self.futar = futar
        self.rail = rail
    }

    /// Line codes known so far ("IC", "S70"), for telling codes from places.
    public var knownShortNames: Set<String> {
        Set((TrainCatalog.knownRouteIds + Array(discovered)).map { $0.removingPrefix("BKK_") })
    }

    public var extendedSearchAvailable: Bool { get async { await rail.isEnabled } }

    /// Every train FUTÁR reports now. Fails only when no request got through.
    public func activeTrains() async throws -> [ActiveTrain] {
        // The search for new lines runs beside the known ones.
        async let discovery = discoveredIds()
        let known = await vehicles(on: TrainCatalog.knownRouteIds)
        let answers = known + (await vehicles(on: discovery.filter { !TrainCatalog.knownRouteIds.contains($0) }))
        try Task.checkCancellation()
        let bodies = answers.compactMap { try? $0.get() }.filter(\.isSuccess)
        if bodies.isEmpty {
            for answer in answers { _ = try answer.get() }
            throw APIError.rejected("A vonatok listája most nem érhető el.")
        }
        let trains = bodies.flatMap { body -> [ActiveTrain] in
            let references = body.data?.references
            return (body.data?.list ?? []).compactMap { dto in
                let vehicle = dto.domain(references)
                guard !vehicle.tripId.isEmpty, vehicle.isTrain else { return nil }
                let route = references?.route(dto.routeId)
                return ActiveTrain(
                    vehicle: vehicle, routeDescription: route?.description ?? route?.longName ?? "",
                    model: dto.model?.trimmed.nonBlank, serviceDate: dto.serviceDate
                )
            }
        }.distinct(by: \.vehicle.vehicleId)
        await rail.learn(Dictionary(trains.map {
            ($0.shortName, LineColors(background: $0.vehicle.routeColor, text: $0.vehicle.routeTextColor))
        }) { $1 })
        return trains
    }

    /// Trains only the extended source lists; nil when it is off.
    public func extendedTrains() async -> [ActiveTrain]? { await rail.activeTrains(now: Date()) }

    /// Origin, delay and stops for the list.
    public func info(_ train: ActiveTrain) async -> TrainTripInfo? {
        guard !train.isSecondary, let trip = await trip(train) else { return nil }
        return TrainTripInfo(
            originName: trip.stopNames.first,
            delaySeconds: TrainListFilter.currentDelaySeconds(trip.calls, vehicleStopSequence: trip.vehicleSequence, now: Date()),
            stopNames: trip.stopNames
        )
    }

    /// Every stop with its times and where the train is now.
    public func detail(_ train: ActiveTrain, fresh: Bool = false) async -> TrainDetail? {
        if train.isSecondary { return await extendedDetail(train, fresh: fresh) }
        guard let trip = await trip(train, maxAgeMs: fresh ? 0 : 20_000) else { return nil }
        let now = Date()
        let reported = trip.vehicleSequence.flatMap { sequence in trip.calls.firstIndex { $0.sequence == sequence } }
            ?? trip.vehicleStopId.flatMap { id in trip.stops.firstIndex { $0.stopId == id } }
        let place = reported.map { TrainPlace(stop: $0, approaching: trip.approachesStop) }
            ?? TrainStopMerge.currentIndex(trip.stops, now: now).map { TrainPlace(stop: $0, approaching: true) }
        return TrainDetail(
            stops: TrainStopMerge.withStates(trip.stops, currentIndex: place?.lastReached),
            currentStopName: place.flatMap { trip.stops[safe: $0.stop]?.name },
            approachesStop: place?.approaching ?? false,
            delaySeconds: TrainListFilter.currentDelaySeconds(trip.calls, vehicleStopSequence: trip.vehicleSequence, now: now)
        )
    }

    /// Adds services, alerts and the stops abroad. The Hungarian stops stay
    /// FUTÁR's.
    public func extended(_ detail: TrainDetail, of train: ActiveTrain, fresh: Bool = false) async -> TrainDetail {
        guard await rail.isEnabled, !train.isSecondary, let number = train.trainNumber else { return detail }
        var copy = detail
        let live = await rail.findLive(number, vehicleId: train.vehicle.vehicleId)?.trip
        guard let id = live?.gtfsId, let date = RailMapper.compactDate(live?.serviceDate),
              let trip = await rail.trip(id, date: date, fresh: fresh) else {
            // Not live there now, but remembered services are worth showing.
            let source = await rail.sourceNumbers([train])[number] ?? number
            if let services = await rail.services(for: [source])[source] {
                let extras = TrainServiceCatalog.extras(services)
                copy.extras = extras.isEmpty ? nil : extras
            }
            return copy
        }
        let rows = RailMapper.stopRows(trip)
        let place = RailMapper.place(trip, rows, now: Date())
        copy.stops = TrainStopMerge.extend(detail.stops, with: rows, currentIndex: place?.lastReached)
        if let place, let row = rows[safe: place.stop], copy.stops.contains(where: { $0.isExtension && $0.stopId == row.stopId }) {
            copy.currentStopName = row.name
            copy.approachesStop = place.approaching
        }
        copy.extras = RailMapper.extras(trip, stopNames: rows.map(\.name))
        copy.alerts = RailMapper.alerts(trip)
        copy.trainName = trip.tripShortName?.trimmed.nonBlank
        return copy
    }

    private func extendedDetail(_ train: ActiveTrain, fresh: Bool) async -> TrainDetail? {
        guard let (id, date) = SecondaryTripId.parse(train.vehicle.tripId),
              let trip = await rail.trip(id, date: date, fresh: fresh) else { return nil }
        let rows = RailMapper.stopRows(trip)
        guard !rows.isEmpty else { return nil }
        let place = RailMapper.place(trip, rows, now: Date())
        let row = place.flatMap { rows[safe: $0.stop] }
        return TrainDetail(
            stops: TrainStopMerge.withStates(rows, currentIndex: place?.lastReached),
            currentStopName: row?.name,
            approachesStop: place?.approaching ?? false,
            delaySeconds: row?.delaySeconds,
            extras: RailMapper.extras(trip, stopNames: rows.map(\.name)), alerts: RailMapper.alerts(trip),
            trainName: trip.tripShortName?.trimmed.nonBlank
        )
    }

    /// Services for the list, by train number.
    public func extras(_ trains: [ActiveTrain]) async -> [String: TrainExtras] {
        let numbers = await rail.sourceNumbers(trains)
        let services = await rail.services(for: Array(numbers.values))
        return numbers.compactMapValues { source in
            services[source].map { TrainServiceCatalog.extras($0) }.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private func trip(_ train: ActiveTrain, maxAgeMs: Int = 2 * 60_000) async -> Trip? {
        let tripId = train.vehicle.tripId, futar = futar
        if maxAgeMs > 0, let cached = await trips.cached(tripId, maxAgeMs: maxAgeMs) { return cached }
        let date = train.serviceDate ?? Budapest.serviceDate(Date())
        return try? await trips.get(tripId, force: true) {
            let response = try await futar.trip(tripId, date: date)
            guard response.isSuccess, let entry = response.data?.entry, !entry.calls.isEmpty else {
                throw APIError.rejected("A vonat adatai most nem érhetők el.")
            }
            let references = response.data?.references, calls = entry.calls
            return Trip(
                stops: calls.enumerated().map { index, call in
                    // Departure where the train leaves, arrival at the terminus.
                    let last = index == calls.lastIndex
                    return TrainStopRow(
                        stopId: call.stopId ?? "", name: references?.stop(call.stopId)?.name ?? "Megálló \(index + 1)",
                        scheduled: last ? call.scheduledArrivalDate : call.scheduledDepartureDate,
                        predicted: last ? futarDate(call.predictedArrivalTime) ?? futarDate(call.predictedDepartureTime) : call.leaving?.predicted,
                        state: .upcoming
                    )
                },
                calls: calls.enumerated().map { index, call in
                    TrainCallTime(
                        sequence: call.stopSequence ?? index, scheduled: call.scheduledArrivalDate,
                        predicted: futarDate(call.predictedArrivalTime) ?? futarDate(call.predictedDepartureTime)
                    )
                },
                stopNames: calls.compactMap { references?.stop($0.stopId)?.name },
                vehicleSequence: entry.vehicle?.stopSequence, vehicleStopId: entry.vehicle?.stopId,
                approachesStop: entry.vehicle?.approachesStop ?? false
            )
        }.value
    }

    // MARK: Stations

    /// The MÁV station a place query names ("szeged", "nyugati").
    public func station(_ query: String) async -> TrainStation? {
        let key = query.folded.trimmed
        guard key.count >= 3 else { return nil }
        let futar = futar
        return (try? await stations.get(key) {
            let response = try await futar.search(query, type: "STOP")
            guard response.isSuccess else { throw APIError.rejected("A kereső most nem érhető el.") }
            let tokens = TrainCatalog.searchTokens(query)
            func score(_ station: TrainStation) -> Int {
                let name = station.name.folded, words = station.name.asciiWords
                if name == key { return 0 }
                if words.contains(key) { return 1 }
                if name.hasPrefix(key) { return 2 }
                return tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } } ? 3 : 9
            }
            // MÁV stations are RAIL; HÉV stops are SUBURBAN_RAILWAY.
            return (response.data?.entry?.stopIds ?? [])
                .compactMap { response.data?.references?.stop($0) }
                .filter { $0.type == "RAIL" }
                .map { TrainStation(stopId: $0.id ?? "", name: $0.name ?? "") }
                .firstMin(by: score).flatMap { score($0) < 9 ? $0 : nil }
        }.value) ?? nil
    }

    /// Trains calling at a station from 90 minutes ago to 3 hours ahead, by trip.
    public func calls(at station: TrainStation) async -> [String: StationCall] {
        let futar = futar
        return (try? await stationCalls.get(station.stopId) {
            let response = try await futar.arrivals(stopId: station.stopId, minutesBefore: 90, minutesAfter: 180)
            guard response.isSuccess else { throw APIError.rejected("Az állomás most nem érhető el.") }
            let now = Date()
            return Dictionary((response.data?.entry?.stopTimes ?? []).compactMap { call in
                guard let tripId = call.tripId, call.canceled != true, let (scheduled, predicted) = call.leaving else { return nil }
                let time = predicted ?? scheduled
                return (tripId, StationCall(
                    stationName: station.name, time: time,
                    delaySeconds: predicted.map { $0.epochSeconds - scheduled.epochSeconds }, passed: time < now
                ))
            }) { $1 }
        }.value) ?? [:]
    }

    private func vehicles(on ids: [String]) async -> [Result<FutarListResponse<FutarVehicle>, any Error>] {
        let chunks = stride(from: 0, to: ids.count, by: Self.routesPerRequest).map {
            Array(ids[$0..<min($0 + Self.routesPerRequest, ids.count)])
        }
        return await concurrentMap(chunks) { [futar] chunk in await Result.catching { try await futar.vehicles(routeIds: chunk) } }
    }

    /// The suburban lines a search turns up.
    private func discoveredIds() async -> [String] {
        if Date().epochMs >= discoveryValidUntilMs {
            let futar = futar
            let answers = await concurrentMap(TrainCatalog.discoveryQueries) { query in try? await futar.search(query, type: "ROUTE") }
            let ids = answers.compactMap { $0 }.filter(\.isSuccess).flatMap { answer in
                (answer.data?.entry?.routeIds ?? []).filter { id in
                    guard let route = answer.data?.references?.route(id) else { return false }
                    return route.routeType == .rail && (route.agencyId ?? "").equalsIgnoringCase(TrainCatalog.mavAgencyId)
                }
            }
            if !ids.isEmpty { discovered = Set(ids) }
            let answered = answers.contains { $0 != nil }
            // A screen left halfway says nothing about the lines.
            if answered || !Task.isCancelled {
                discoveryValidUntilMs = Date().epochMs + (answered ? 6 * 3_600_000 : 10 * 60_000)
            }
        }
        return discovered.sorted()
    }
}

extension Result where Failure == any Error {
    public static func catching(_ body: () async throws -> Success) async -> Self {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
}
