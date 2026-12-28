import Foundation

/// Vehicles, trips and lines from FUTÁR, with the stretch abroad of a train
/// from the extended source.
public final class VehicleRepository: Sendable {
    private static let noVehicle = APIError.rejected("Nincs aktív jármű ezen a járaton.")

    private let futar: FutarClient
    private let rail: ExtendedRailRepository
    private let stopTimes = TimedCache<String, [TripStopTime]>(ttlMs: 60_000, maxEntries: 64)
    private let origins = TimedCache<String, String>(ttlMs: 12 * 3_600_000, maxEntries: 200)

    init(futar: FutarClient, rail: ExtendedRailRepository) {
        self.futar = futar
        self.rail = rail
    }

    private struct TripAnswer {
        var entry: FutarTripEntry
        var references: FutarReferences?
        /// The service date it runs on.
        var day: String
    }

    /// How late yesterday's run may still be on the road.
    private static let lateSeconds = 6 * 3_600

    /// One trip's answer. FUTÁR knows every trip under each date, and only one of
    /// them is on the road: a train that left before midnight belongs to
    /// yesterday until it arrives. `day` is the date when it is already known.
    private func tripDetails(
        _ tripId: String, at date: Date = Date(), day known: String? = nil, references: Bool = true
    ) async throws -> TripAnswer {
        var failure: any Error = APIError.rejected("A járathoz nem érkezett adat.")
        var timetables: [TripAnswer] = [], isIncomplete = false
        let today = Budapest.serviceDate(date), yesterday = Budapest.serviceDate(Budapest.previousDay(date))
        for day in known.map({ [$0] }) ?? [today, yesterday] {
            // Yesterday's run left a day before today's: it may have ended long ago.
            if day == yesterday, let end = timetables.first?.entry.calls.last?.scheduledArrivalDate,
               end.epochSeconds - 24 * 3_600 + Self.lateSeconds < date.epochSeconds { continue }
            do {
                let response = try await futar.trip(tripId, date: day, references: references)
                if response.isSuccess, let entry = response.data?.entry, !entry.calls.isEmpty || entry.vehicle != nil {
                    let answer = TripAnswer(entry: entry, references: response.data?.references, day: day)
                    if entry.vehicle != nil { return answer }
                    timetables.append(answer)
                }
            } catch where error.isCancellation || error is URLError {
                // Without a connection the other date would only make the rider wait longer.
                if let known = timetables.first, !error.isCancellation { return known }
                throw error
            } catch {
                failure = error
                isIncomplete = true
            }
        }
        // No vehicle on either: the one that runs at that time. When a day did not answer, the other one must not stand in for it.
        if let nearest = timetables.min(by: { $0.entry.seconds(from: date) < $1.entry.seconds(from: date) }),
           !isIncomplete || nearest.entry.seconds(from: date) <= Double(Self.lateSeconds) { return nearest }
        throw failure
    }

    /// The day is certain once a vehicle was seen on it.
    private static func knownDay(_ journey: OnboardJourney?) -> String? {
        journey.flatMap { $0.vehicle.hasValidLocation ? $0.serviceDay : nil }
    }

    // MARK: Trip times

    public func tripStopTimes(_ tripId: String, departureAt: Date, force: Bool = false) async throws -> [TripStopTime] {
        guard !tripId.isEmpty else { return [] }
        return try await stopTimes.get(tripId, force: force) { [self] in
            let answer = try await tripDetails(tripId, at: departureAt)
            let (entry, references) = (answer.entry, answer.references)
            let times = entry.calls.enumerated().compactMap { index, call -> TripStopTime? in
                guard let id = call.stopId, let scheduled = call.scheduledArrivalDate else { return nil }
                let stop = references?.stop(id)
                return TripStopTime(
                    stopId: id, stopSequence: call.stopSequence ?? index, scheduled: scheduled,
                    predicted: futarDate(call.predictedArrivalTime) ?? futarDate(call.predictedDepartureTime),
                    scheduledDeparture: futarDate(call.departureTime), predictedDeparture: futarDate(call.predictedDepartureTime),
                    dropOffAllowed: call.dropOffAllowed, name: stop?.name ?? "", lat: stop?.lat ?? 0, lon: stop?.lon ?? 0
                )
            }
            if times.isEmpty { throw APIError.rejected("A járathoz nem érkezett időadat.") }
            return times
        }.value
    }

    // MARK: Vehicles

    public func vehicles(near point: GeoPt, radius: Int) async throws -> [TrackedVehicle] {
        let response = try await futar.vehicles(near: point, radius: radius)
        guard response.isSuccess else { throw APIError.rejected("A járművek most nem érhetők el.") }
        return (response.data?.list ?? []).map { $0.domain(response.data?.references) }
    }

    /// The vehicles matching a rolling phone trace, best first.
    public func onboard(_ samples: [OnboardPositionSample]) async throws -> [TrackedVehicle] {
        guard !samples.isEmpty else { return [] }
        let response = try await futar.onboard(samples)
        guard response.isSuccess else { throw APIError.rejected("A járművek most nem érhetők el.") }
        return (response.data?.list ?? []).map { $0.domain(response.data?.references) }
    }

    public func vehicles(routeId: String) async throws -> [TrackedVehicle] {
        let response = try await futar.vehicles(routeIds: [routeId])
        guard response.isSuccess else { throw APIError.rejected("A járművek most nem érhetők el.") }
        let vehicles = (response.data?.list ?? []).map { $0.domain(response.data?.references, routeId: routeId) }
        guard vehicles.contains(where: \.isTrain) else { return vehicles }
        return await concurrentMap(vehicles) { [self] vehicle in
            guard vehicle.isTrain, vehicle.originStopName?.nonBlank == nil, !vehicle.tripId.isEmpty else { return vehicle }
            var copy = vehicle
            copy.originStopName = await origin(of: vehicle.tripId)
            return copy
        }
    }

    private func origin(of tripId: String) async -> String? {
        try? await origins.get(tripId) { [self] in
            let answer = try await tripDetails(tripId)
            guard let name = answer.references?.stop(answer.entry.calls.first?.stopId)?.name?.nonBlank else { throw Self.noVehicle }
            return name
        }.value
    }

    /// The vehicle running a trip right now, nil when FUTÁR has none.
    public func vehicle(tripId: String) async throws -> TrackedVehicle? {
        let answer = try await tripDetails(tripId)
        let vehicle = Self.vehicle(tripId, answer.entry, answer.references)
        return vehicle.hasValidLocation || !vehicle.vehicleId.isEmpty ? vehicle : nil
    }

    private static func vehicle(_ tripId: String, _ entry: FutarTripEntry, _ references: FutarReferences?) -> TrackedVehicle {
        let trip = references?.trip(tripId), route = references?.route(trip?.routeId)
        let live = entry.vehicle, status = entry.status
        let position = live?.location ?? status?.position ?? status?.lastKnownLocation
        return TrackedVehicle(
            vehicleId: live?.vehicleId ?? status?.vehicleId ?? "", tripId: tripId,
            routeId: live?.routeId ?? trip?.routeId ?? "", routeShortName: route?.displayName ?? "",
            routeType: RouteType(api: route?.type), agencyId: route?.agencyId ?? "",
            routeColor: route?.hexColor ?? RouteColors.fallback, routeTextColor: route?.hexTextColor ?? "#FFFFFF",
            headsign: (live?.label ?? trip?.tripHeadsign ?? "").withoutCoolMark, lat: position?.lat ?? 0, lon: position?.lon ?? 0,
            bearing: live?.bearing ?? status?.orientation ?? status?.lastKnownOrientation ?? 0,
            scheduleDeviation: status?.scheduleDeviation ?? 0,
            closestStopId: live?.stopId ?? status?.closestStop
                ?? live?.stopSequence.flatMap { sequence in entry.calls.first { $0.stopSequence == sequence }?.stopId },
            nextStopId: status?.nextStop, nextStopTimeOffset: status?.nextStopTimeOffset,
            distanceAlongTrip: status?.distanceAlongTrip ?? 0, totalDistanceAlongTrip: status?.totalDistanceAlongTrip ?? 0,
            lastUpdate: futarDate(live?.lastUpdateTime), licensePlate: live?.licensePlate, model: live?.model,
            stale: live?.stale ?? false, deviated: live?.deviated ?? false, stopDistancePercent: live?.stopDistancePercent,
            approachesStop: live?.approachesStop ?? false
        )
    }

    // MARK: Journeys

    /// The whole journey of a trip. With `requireVehicle` a trip without a live
    /// position fails instead of showing the timetable alone. `departure` tells
    /// which day's run is meant, now when left out.
    public func journey(
        tripId: String, vehicleId: String = "", requireVehicle: Bool = false, previous: OnboardJourney? = nil, departure: Date? = nil
    ) async throws -> OnboardJourney {
        if SecondaryTripId.isSecondary(tripId) { return try await rail.journey(tripId, previous: previous) }
        let answer = try await tripDetails(tripId, at: departure ?? Date(), day: Self.knownDay(previous))
        let (entry, references) = (answer.entry, answer.references)
        let trip = references?.trip(tripId)
        let route = references?.route(trip?.routeId)
        let stops = entry.calls.enumerated().map { index, call -> JourneyStop in
            let stop = references?.stop(call.stopId)
            return JourneyStop(
                stop: TransitStop(
                    id: call.stopId ?? "", name: stop?.name ?? "Megálló \(index + 1)", code: stop?.code,
                    lat: stop?.lat ?? 0, lon: stop?.lon ?? 0, wheelchairAccessible: stop?.wheelchairBoarding == true
                ),
                sequence: call.stopSequence ?? index,
                scheduledArrival: call.scheduledArrivalDate ?? Date(epoch: 0),
                predictedArrival: futarDate(call.predictedArrivalTime),
                plannedDeparture: call.scheduledDepartureDate,
                predictedDeparture: futarDate(call.predictedDepartureTime),
                dropOffAllowed: call.dropOffAllowed
            )
        }
        var vehicle = Self.vehicle(tripId, entry, references)
        if entry.vehicle == nil, let last = previous?.vehicle {
            // A gap in the feed: the last known place, marked as old.
            if last.hasValidLocation { vehicle = last }
            vehicle.stale = true
        }
        if vehicle.vehicleId.isEmpty { vehicle.vehicleId = vehicleId.ifBlank("ghost_\(tripId)") }
        vehicle.licensePlate = vehicle.licensePlate ?? previous?.vehicle.licensePlate

        let from = previous?.currentStop.flatMap { stop in
            stops.firstIndex { $0.sequence == stop.sequence && $0.stop.id == stop.stop.id }
        } ?? 0
        let sequence = entry.vehicle?.stopSequence
        let reported = [entry.vehicle?.stopId, vehicle.closestStopId].lazy.compactMap { $0 }
            .compactMap { Self.occurrence(of: $0, in: stops, sequence: sequence, from: from) }.first
            ?? sequence.flatMap { sequence in stops.firstIndex { $0.sequence == sequence } }
        var journey = OnboardJourney(
            vehicle: vehicle,
            route: route?.domain ?? TransitRoute(id: trip?.routeId ?? "", shortName: ""),
            tripId: tripId, stops: stops, currentStopIndex: from, encodedPolyline: entry.polyline?.points, serviceDay: answer.day
        )
        if let reported {
            journey.place(at: reported, approaching: vehicle.approachesStop, reached: previous == nil ? nil : from, now: Date())
        }
        journey = journey.settingDestination(previous?.destinationStop.flatMap { stop in
            stops.firstIndex { $0.sequence == stop.sequence && $0.stop.id == stop.stop.id }
        })
        journey.alerts = Self.alerts(entry, references)
        journey.onRequest = entry.mayRequireBooking
        if journey.route.isTrain {
            // Only trains that leave the country get anything from the other source, and it may take half a minute.
            // Once it gave stops they have to stay.
            if previous?.stops.contains(where: \.isExtension) == true {
                journey = await rail.extend(journey, previous: previous)
            } else {
                let known = journey
                journey = await within(seconds: 4) { [rail] in await rail.extend(known, previous: previous) } ?? known
            }
        }
        if requireVehicle && !journey.vehicle.hasValidLocation { throw Self.noVehicle }
        return journey
    }

    /// The same journey with fresh times and position; the shape and stops stay.
    public func refresh(_ journey: OnboardJourney) async throws -> OnboardJourney {
        if SecondaryTripId.isSecondary(journey.tripId) || journey.stops.contains(where: \.isExtension) {
            return try await self.journey(tripId: journey.tripId, vehicleId: journey.vehicle.vehicleId, previous: journey)
        }
        let entry = try await tripDetails(journey.tripId, day: Self.knownDay(journey), references: false).entry
        var fresh = Self.merging(entry, into: journey)
        // The short answer names a new alert without its text: that comes with the next full look.
        let ids = entry.alertIds ?? []
        fresh.alerts.removeAll { !ids.contains($0.id) }
        return fresh
    }

    private static func alerts(_ entry: FutarTripEntry, _ references: FutarReferences?) -> [ServiceAlert] {
        (entry.alertIds ?? []).distinct { $0 }.compactMap { references?.alert($0)?.domain }
    }

    static func merging(_ entry: FutarTripEntry, into journey: OnboardJourney, now: Date = Date()) -> OnboardJourney {
        let bySequence = Dictionary(entry.calls.compactMap { call in call.stopSequence.map { ($0, call) } }) { $1 }
        let byStop = Dictionary(entry.calls.compactMap { call in call.stopId.map { ($0, call) } }) { $1 }
        var copy = journey
        for index in copy.stops.indices {
            let stop = copy.stops[index]
            guard let call = bySequence[stop.sequence] ?? byStop[stop.stop.id] else { continue }
            copy.stops[index].scheduledArrival = call.scheduledArrivalDate ?? stop.scheduledArrival
            copy.stops[index].plannedDeparture = call.scheduledDepartureDate ?? stop.plannedDeparture
            copy.stops[index].predictedArrival = futarDate(call.predictedArrivalTime)
            copy.stops[index].predictedDeparture = futarDate(call.predictedDepartureTime)
        }
        guard let live = entry.vehicle else {
            copy.vehicle.stale = true
            return copy.settingDestination(journey.destinationStopIndex)
        }
        let reported = live.stopId.flatMap {
            occurrence(of: $0, in: journey.stops, sequence: live.stopSequence, from: journey.currentStopIndex)
        } ?? live.stopSequence.flatMap { sequence in journey.stops.firstIndex { $0.sequence == sequence } }
        copy.vehicle.lat = live.location?.lat ?? copy.vehicle.lat
        copy.vehicle.lon = live.location?.lon ?? copy.vehicle.lon
        if let reported {
            copy.place(at: reported, approaching: live.approachesStop, reached: journey.currentStopIndex, now: now)
        }
        copy.vehicle.bearing = live.bearing ?? copy.vehicle.bearing
        copy.vehicle.closestStopId = live.stopId ?? copy.vehicle.closestStopId
        copy.vehicle.lastUpdate = futarDate(live.lastUpdateTime) ?? copy.vehicle.lastUpdate
        copy.vehicle.licensePlate = live.licensePlate ?? copy.vehicle.licensePlate
        copy.vehicle.model = live.model ?? copy.vehicle.model
        copy.vehicle.stale = live.stale ?? false
        copy.vehicle.deviated = live.deviated ?? false
        copy.vehicle.stopDistancePercent = live.stopDistancePercent ?? copy.vehicle.stopDistancePercent
        if copy.vehicle.vehicleId.hasPrefix("ghost_"), let id = live.vehicleId { copy.vehicle.vehicleId = id }
        return copy.settingDestination(journey.destinationStopIndex)
    }

    /// A loop line calls at a stop twice: the sequence decides, else the first
    /// call not yet behind the vehicle.
    public static func occurrence(of stopId: String, in stops: [JourneyStop], sequence: Int?, from: Int) -> Int? {
        let calls = stops.indices.filter { stops[$0].stop.id == stopId }
        if calls.count <= 1 { return calls.first }
        if let sequence, let match = calls.first(where: { stops[$0].sequence == sequence }) { return match }
        return calls.first { $0 >= from } ?? calls.last
    }

    // MARK: Lines

    /// Lines whose number starts with what was typed. "4-6" means both.
    public func lines(numbered typed: String) async throws -> [TransitRoute] {
        let numbers = Self.numbers(in: typed)
        let found = try await concurrentMap(numbers) { number in await Result.awaiting { try await self.searchRoutes(number) } }.map { try $0.get() }
        // The server also returns lines that only resemble the number.
        let own = zip(numbers, found).map { number, routes in
            routes.filter { numbers.count > 1 ? $0.shortName.uppercased() == number : $0.shortName.uppercased().hasPrefix(number) }
        }
        // The two trams first, and only then a bus 4 and a bus 6 somewhere else.
        return (0..<(own.map(\.count).max() ?? 0)).flatMap { index in own.compactMap { $0[safe: index] } }.distinct(by: \.id)
    }

    static func numbers(in typed: String) -> [String] {
        let text = typed.trimmed.uppercased()
        let parts = text.split(whereSeparator: { "-–/ ".contains($0) }).map(String.init)
        return parts.count > 1 && parts.allSatisfy { $0.first?.isNumber == true } ? parts : [text]
    }

    func searchRoutes(_ query: String) async throws -> [TransitRoute] {
        let response = try await futar.search(query, type: "ROUTE")
        guard response.isSuccess else { throw APIError.rejected("A kereső most nem érhető el.") }
        let wanted = query.trimmed.uppercased()
        return (response.data?.entry?.routeIds ?? [])
            .compactMap { response.data?.references?.route($0)?.domain }
            .sorted { route in
                let name = route.shortName.uppercased()
                return (name == wanted ? "0" : name.hasPrefix(wanted) ? "1" : "2") + RouteOrder.naturalKey(name)
            }
    }

    /// The stop patterns of a line and where its riders can change.
    public func line(_ routeId: String) async throws -> RouteLineSource {
        let response = try await futar.route(routeId)
        guard response.isSuccess, let entry = response.data?.entry else { throw APIError.rejected("Ez a járat nem található.") }
        let references = response.data?.references
        let route = references?.route(routeId)?.domain ?? TransitRoute(id: routeId, shortName: entry.shortName ?? routeId)
        let patterns = (entry.variants ?? []).compactMap { variant -> RouteStopPattern? in
            let stops = (variant.stopIds ?? []).compactMap { references?.stop($0)?.domain }
            return stops.isEmpty ? nil : RouteStopPattern(
                headsign: (variant.headsign?.trimmed ?? "").restoringPlus, stops: stops, direction: variant.direction ?? ""
            )
        }
        func key(_ name: String) -> String { name.uppercased().filter { $0.isLetter || $0.isNumber } }
        let own = key(route.shortName)
        let transfers = patterns.flatMap(\.stops).distinct(by: \.id).map { stop in
            let lines = stop.routeIds.filter { $0 != routeId }
                .compactMap { references?.route($0) }
                .filter { key($0.displayName) != own && !$0.isReplacement }
                .sorted { "\(RouteOrder.rank($0.routeType, $0.displayName))" + RouteOrder.naturalKey($0.displayName) }
                .map { TransferLine(shortName: $0.displayName, color: $0.hexColor, rank: RouteOrder.rank($0.routeType, $0.displayName)) }
                .distinct(by: \.shortName)
            return (stop.id, lines)
        }
        return RouteLineSource(route: route, patterns: patterns, transfersByStop: Dictionary(uniqueKeysWithValues: transfers))
    }

    // MARK: Rides FUTÁR has no live vehicle for

    /// Trips passing the stops around the phone whose line and timetable fit its
    /// trace. Volán buses often have no live vehicle.
    public func timetableRides(_ fixes: [Fix], stops repository: StopRepository, now: Date = Date()) async -> [TimetableRideCandidate] {
        guard TimetableRideMatcher.hasUsableTrace(fixes), let last = fixes.firstMax(by: { $0.timeMs }) else { return [] }
        let point = GeoPt(lat: last.lat, lon: last.lon)
        let stops = Array(((try? await repository.nearby(point, radius: 300)) ?? []).prefix(4))
        let departures = await concurrentMap(stops) { stop in
            (try? await repository.recentDepartures(stop.id, minutesBefore: 40, minutesAfter: 10)) ?? []
        }.flatMap { $0 }
        let trips = departures
            .filter { !$0.tripId.isBlank && !$0.routeShortName.trimmed.matches("^M\\d$") }
            .distinct(by: \.tripId)
            .sorted { abs($0.scheduledArrival.epochSeconds - now.epochSeconds) }
            .prefix(12)
        return await concurrentMap(Array(trips)) { [self] departure -> TimetableRideCandidate? in
            guard let journey = try? await journey(tripId: departure.tripId),
                  let timetable = TripTimetable.create(stops: journey.stops, shape: journey.encodedPolyline.map(Polyline.decode)),
                  let fit = TimetableRideMatcher.fit(timetable, fixes: fixes) else { return nil }
            // Only a train's vehicle may have been moved by the extended source.
            let vehicle = journey.route.isTrain ? try? await vehicle(tripId: departure.tripId) : journey.vehicle
            let live = vehicle.flatMap { vehicle -> TrackedVehicle? in
                vehicle.hasValidLocation
                    && vehicle.hasFreshPosition(now: now, maxAgeSeconds: BoardingDetector.vehicleMaxAgeSeconds)
                    && vehicle.distance(fromLat: last.lat, lon: last.lon) <= Self.liveNearMeters
                    && TimetableRideMatcher.liveMatches(timetable, riderDelaySeconds: fit.delaySeconds, vehicle: vehicle)
                    ? vehicle : nil
            }
            return TimetableRideCandidate(journey: journey, timetable: timetable, fit: fit, liveVehicle: live)
        }.compactMap { $0 }
    }

    /// A live vehicle this close to the phone is the rider's own.
    public static let liveNearMeters = 500.0
}
