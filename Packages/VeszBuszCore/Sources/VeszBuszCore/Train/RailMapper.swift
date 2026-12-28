import Foundation

/// Badge colours of a line, "#RRGGBB".
struct LineColors: Hashable, Sendable {
    var background: String
    var text: String
}

/// Turns the extended source's answers into the app's models.
enum RailMapper {
    /// Rows older than this count as stale.
    private static let staleAfterSeconds = 300
    private static let defaultColors = LineColors(background: "#2E5EA8", text: "#FFFFFF")
    /// White and silver vanish on a light card.
    private static let unusableColors: Set = ["FEFEFE", "FFFFFF", "C0C0C0"]
    /// Category word of the train name → FUTÁR's line code.
    private static let categoryCodes = [
        "szemelyvonat": "Sz", "intercity": "IC", "interregio": "IR", "sebesvonat": "S", "eurocity": "EC",
        "euronight": "EN", "railjet": "RJ", "xpress": "rjx", "gyorsvonat": "Gy", "euroregio": "ER",
        "expresszvonat": "Ex",
    ]

    /// "IC", "S70": the first word of the route name, else the train category.
    static func lineCode(routeName: String?, tripName: String?) -> String {
        let first = (routeName ?? "").trimmed.before(" ")
        if first.matches("^[A-Za-z]{1,3}\\d{0,4}$") { return first }
        let name = TrainNumbers.nameWithoutNumber(tripName).folded
        return categoryCodes[name.afterLast(" ", else: name)] ?? "V"
    }

    static func colors(_ code: String, _ route: RailRoute?, known: [String: LineColors]) -> LineColors {
        if let known = known[code] { return known }
        guard let background = route?.color?.trimmed.uppercased(), background.count == 6,
              !unusableColors.contains(background) else { return defaultColors }
        let text = route?.textColor?.trimmed ?? ""
        return LineColors(background: "#\(background)", text: text.count == 6 ? "#\(text)" : "#FFFFFF")
    }

    /// The route name when it reads as one; some are long lists of numbers.
    static func routeName(_ longName: String?) -> String {
        let name = (longName ?? "").trimmed
        return name.count <= 32 && !name.contains("/") ? name : ""
    }

    /// "945514150115" (UIC) becomes "415 011", the number painted on the unit.
    static func runningNumber(_ uic: String?) -> String? {
        guard let digits = uic?.trimmed, digits.count == 12, digits.allSatisfy(\.isNumber) else { return nil }
        let all = Array(digits)
        return String(all[5..<8]) + " " + String(all[8..<11])
    }

    /// "STADLER-FLIRT" becomes "Stadler Flirt".
    static func prettyModel(_ model: String?) -> String? {
        model?.split { $0 == "-" || $0 == " " }.map { $0.lowercased().capitalized }.joined(separator: " ").nonBlank
    }

    /// "2026-10-05" becomes "20261005".
    static func compactDate(_ date: String?) -> String? {
        guard let compact = date?.replacingOccurrences(of: "-", with: ""), compact.count == 8,
              compact.allSatisfy(\.isNumber) else { return nil }
        return compact
    }

    static func dashedDate(_ compact: String) -> String {
        "\(compact.prefix(4))-\(compact.dropFirst(4).prefix(2))-\(compact.dropFirst(6).prefix(2))"
    }

    /// FUTÁR's id for the same unit, so ride history counts it as one vehicle.
    static func vehicleId(_ vehicle: RailVehicle) -> String {
        vehicle.uicCode?.trimmed.nonBlank.map { "BKK_\($0)" } ?? "x2:\(vehicle.vehicleId ?? "")"
    }

    private static func isStale(_ updated: Date?, now: Date) -> Bool {
        updated.map { now.epochSeconds - $0.epochSeconds > staleAfterSeconds } ?? true
    }

    static func activeTrain(_ dto: RailVehicle, now: Date, known: [String: LineColors]) -> ActiveTrain? {
        guard let trip = dto.trip, let tripId = trip.gtfsId?.nonBlank, let date = compactDate(trip.serviceDate)
        else { return nil }
        let code = lineCode(routeName: trip.route?.longName, tripName: trip.tripShortName)
        let colors = colors(code, trip.route, known: known)
        let updated = dto.lastUpdated.map { Date(epoch: $0) }
        let vehicle = TrackedVehicle(
            vehicleId: vehicleId(dto), tripId: SecondaryTripId.make(tripId, serviceDate: date), routeId: "BKK_\(code)",
            routeShortName: code, routeType: .rail, agencyId: TrainCatalog.mavAgencyId,
            routeColor: colors.background, routeTextColor: colors.text, headsign: trip.tripHeadsign ?? "",
            lat: dto.lat ?? 0, lon: dto.lon ?? 0, bearing: dto.heading ?? 0, speed: dto.speed,
            closestStopId: dto.stopRelationship?.stop?.gtfsId,
            closestStopName: dto.stopRelationship?.stop?.name ?? dto.nextStop?.stop?.name,
            lastUpdate: updated, licensePlate: runningNumber(dto.uicCode), stale: isStale(updated, now: now),
            approachesStop: dto.stopRelationship?.stop == nil ? dto.nextStop != nil : dto.approachesStop
        )
        let names = [TrainNumbers.nameWithoutNumber(trip.tripShortName), routeName(trip.route?.longName)]
        return ActiveTrain(
            vehicle: vehicle,
            routeDescription: names.filter { !$0.isBlank }.distinct { $0 }.joined(separator: " · "),
            model: prettyModel(dto.vehicleModel),
            serviceDate: date,
            trainNumber: TrainNumbers.fromName(trip.tripShortName)
        )
    }

    static func services(_ services: [RailService]?) -> [TrainService] {
        (services ?? []).compactMap { service in
            service.name?.trimmed.nonBlank.map {
                TrainService(name: $0, fromStopIndex: service.fromStopIndex, tillStopIndex: service.tillStopIndex)
            }
        }
    }

    static func extras(_ trip: RailTrip, stopNames: [String]) -> TrainExtras? {
        let extras = TrainServiceCatalog.extras(
            services(trip.infoServices), stopNames: stopNames, runningDays: trip.serviceDescriptions ?? []
        )
        return extras.isEmpty ? nil : extras
    }

    static func alerts(_ trip: RailTrip) -> [String] {
        (trip.alerts ?? [])
            .compactMap { $0.alertDescriptionText?.trimmed.nonBlank ?? $0.alertHeaderText?.trimmed.nonBlank }
            .distinct { $0 }
    }

    static func stopRows(_ trip: RailTrip) -> [TrainStopRow] {
        (trip.stoptimesForDate ?? []).enumerated().map { index, call in
            func date(_ seconds: Int?) -> Date? { call.serviceDay.flatMap { day in seconds.map { Date(epoch: day + $0) } } }
            return TrainStopRow(
                stopId: call.stop?.gtfsId ?? "", name: call.stop?.name ?? "Megálló \(index + 1)",
                scheduled: date(call.scheduledDeparture ?? call.scheduledArrival),
                predicted: call.realtime == true ? date(call.realtimeDeparture ?? call.realtimeArrival) : nil,
                state: .upcoming
            )
        }
    }

    /// Where the source places the train, or the clock without a position.
    static func place(_ trip: RailTrip, _ stops: [TrainStopRow], now: Date) -> TrainPlace? {
        let position = trip.vehiclePositions?.first
        if let id = position?.stopRelationship?.stop?.gtfsId, let index = stops.firstIndex(where: { $0.stopId == id }) {
            return TrainPlace(stop: index, approaching: position?.approachesStop == true)
        }
        return TrainStopMerge.currentIndex(stops, now: now).map { TrainPlace(stop: $0, approaching: true) }
    }

    private static func journeyStops(_ trip: RailTrip) -> [JourneyStop] {
        (trip.stoptimesForDate ?? []).enumerated().map { index, call in
            let day = call.serviceDay ?? 0
            func live(_ seconds: Int?) -> Date? { call.realtime == true ? seconds.map { Date(epoch: day + $0) } : nil }
            return JourneyStop(
                stop: TransitStop(
                    id: call.stop?.gtfsId ?? "", name: call.stop?.name ?? "Megálló \(index + 1)",
                    code: call.stop?.platformCode, lat: call.stop?.lat ?? 0, lon: call.stop?.lon ?? 0
                ),
                sequence: index,
                scheduledArrival: Date(epoch: day + (call.scheduledArrival ?? call.scheduledDeparture ?? 0)),
                predictedArrival: live(call.realtimeArrival ?? call.realtimeDeparture),
                plannedDeparture: Date(epoch: day + (call.scheduledDeparture ?? call.scheduledArrival ?? 0)),
                predictedDeparture: live(call.realtimeDeparture ?? call.realtimeArrival)
            )
        }
    }

    /// A journey of a trip only this source knows, built the way a FUTÁR refresh
    /// builds one. Without a position the last one is kept, marked stale.
    static func journey(
        _ trip: RailTrip, tripId: String, previous: OnboardJourney?, now: Date, known: [String: LineColors]
    ) -> OnboardJourney? {
        let stops = journeyStops(trip)
        guard !stops.isEmpty else { return nil }
        let code = lineCode(routeName: trip.route?.longName, tripName: trip.tripShortName)
        let colors = colors(code, trip.route, known: known)
        let position = trip.vehiclePositions?.first
        let vehicle: TrackedVehicle
        if let position {
            let updated = position.lastUpdated.map { Date(epoch: $0) }
            vehicle = TrackedVehicle(
                vehicleId: previous?.vehicle.vehicleId ?? vehicleId(position), tripId: tripId, routeId: "BKK_\(code)",
                routeShortName: code, routeType: .rail, agencyId: TrainCatalog.mavAgencyId,
                routeColor: colors.background, routeTextColor: colors.text, headsign: trip.tripHeadsign ?? "",
                lat: position.lat ?? previous?.vehicle.lat ?? 0, lon: position.lon ?? previous?.vehicle.lon ?? 0,
                bearing: position.heading ?? previous?.vehicle.bearing ?? 0, speed: position.speed,
                closestStopId: position.stopRelationship?.stop?.gtfsId,
                closestStopName: position.stopRelationship?.stop?.name, lastUpdate: updated,
                licensePlate: runningNumber(position.uicCode) ?? previous?.vehicle.licensePlate,
                stale: isStale(updated, now: now)
            )
        } else if var last = previous?.vehicle {
            last.stale = true
            vehicle = last
        } else {
            return nil
        }
        let from = previous?.currentStopIndex ?? 0
        let atVehicle = position?.stopRelationship?.stop?.gtfsId.flatMap { id in
            stops.indices.first { $0 >= from && stops[$0].stop.id == id } ?? stops.firstIndex { $0.stop.id == id }
        }
        let current = previous?.currentStopIndex.clamped(to: 0...stops.lastIndex)
            ?? place(trip, stopRows(trip), now: now)?.lastReached ?? 0
        var journey = OnboardJourney(
            vehicle: vehicle,
            route: TransitRoute(
                id: "BKK_\(code)", shortName: code, longName: routeName(trip.route?.longName),
                color: colors.background, textColor: colors.text, type: .rail, agencyId: TrainCatalog.mavAgencyId
            ),
            tripId: tripId,
            stops: stops,
            currentStopIndex: current,
            encodedPolyline: trip.tripGeometry?.points ?? previous?.encodedPolyline
        )
        if let atVehicle {
            journey.place(
                at: atVehicle, approaching: position?.approachesStop == true, reached: previous?.currentStopIndex, now: now
            )
        }
        return journey.settingDestination(previous?.destinationStopIndex.flatMap { stops.indices.contains($0) ? $0 : nil })
    }

    /// A FUTÁR train journey extended with the stops before and after it (the
    /// stretch abroad). Abroad, where FUTÁR loses the train, the position comes
    /// from `trip`. Nil when there is nothing to add or the two don't line up.
    static func extend(_ primary: OnboardJourney, with trip: RailTrip, previous: OnboardJourney?, now: Date) -> OnboardJourney? {
        let home = primary.stops, all = journeyStops(trip)
        guard let first = home.first, let last = home.last else { return nil }
        func key(_ stop: JourneyStop) -> String { TrainStopMerge.stationKey(stop.stop.id) }
        guard let start = all.firstIndex(where: { key($0) == key(first) }),
              let end = all.lastIndex(where: { key($0) == key(last) }),
              end >= start, !(start == 0 && end == all.lastIndex) else { return nil }

        // Sequences FUTÁR never uses, stable from one refresh to the next.
        func added(_ index: Int, sequence: Int) -> JourneyStop {
            var stop = all[index]
            stop.sequence = sequence
            stop.isExtension = true
            return stop
        }
        let before = (0..<start).map { added($0, sequence: first.sequence - (start - $0)) }
        let after = ((end + 1)..<all.count).map { added($0, sequence: last.sequence + ($0 - end)) }
        let stops = before + home + after
        let homeRange = before.count..<(before.count + home.count)

        let position = trip.vehiclePositions?.first
        let sourceIndex: Int? = position?.stopRelationship?.stop?.gtfsId
            .flatMap { id in all.firstIndex { $0.stop.id == id } }
            .flatMap { index in
                if index < start { return index }
                if index > end { return homeRange.upperBound + index - end - 1 }
                return home.firstIndex { key($0) == key(all[index]) }.map { before.count + $0 }
            }
        let abroad = sourceIndex.map { !homeRange.contains($0) } ?? false
        let futarLive = primary.vehicle.hasValidLocation && !primary.vehicle.stale
        func index(of stop: JourneyStop?) -> Int? {
            stop.flatMap { stop in stops.firstIndex { $0.sequence == stop.sequence && $0.stop.id == stop.stop.id } }
        }
        let atHome = before.count + primary.currentStopIndex
        let seen = index(of: previous?.currentStop)
        var copy = primary
        copy.stops = stops
        // When neither source knows, stay where the train was last seen.
        copy.currentStopIndex = futarLive ? atHome : seen ?? atHome
        if let sourceIndex, abroad || !futarLive {
            copy.place(at: sourceIndex, approaching: position?.approachesStop == true, reached: seen, now: now)
        }
        if let position, let lat = position.lat, let lon = position.lon, abroad || !futarLive {
            copy.vehicle.lat = lat
            copy.vehicle.lon = lon
            copy.vehicle.bearing = position.heading ?? primary.vehicle.bearing
            copy.vehicle.speed = position.speed
            copy.vehicle.closestStopId = position.stopRelationship?.stop?.gtfsId
            copy.vehicle.closestStopName = position.stopRelationship?.stop?.name
            copy.vehicle.lastUpdate = position.lastUpdated.map { Date(epoch: $0) }
            copy.vehicle.stale = isStale(copy.vehicle.lastUpdate, now: now)
            copy.vehicle.deviated = false
            copy.vehicle.stopDistancePercent = nil
        }
        // FUTÁR's shape ends at the border.
        copy.encodedPolyline = trip.tripGeometry?.points ?? primary.encodedPolyline
        return copy.settingDestination(
            index(of: previous?.destinationStop) ?? primary.destinationStopIndex.map { $0 + before.count }
        )
    }
}
