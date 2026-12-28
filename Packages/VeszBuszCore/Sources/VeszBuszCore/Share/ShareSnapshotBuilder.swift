import Foundation

/// Turns the tracked journey into the public, stop-level snapshot. The vehicle
/// position, the plate and the phone's own location never leave here.
enum ShareSnapshotBuilder {
    private static let stopsBeforeCurrent = 2
    private static let stopsAfterDestination = 3
    private static let maxStops = 150

    static func single(
        _ journey: OnboardJourney, boardingStopIndex: Int, now: Date, phase: String = "riding"
    ) -> ShareSnapshot? {
        let stops = journey.stops
        guard !stops.isEmpty else { return nil }
        let last = stops.lastIndex
        // The viewers expect the stop the vehicle is at or heading to.
        let current = (journey.currentStopIndex + (journey.isUnderway ? 1 : 0)).clamped(to: 0...last)
        let destination = (journey.destinationStopIndex ?? last).clamped(to: 0...last)
        let board = boardingStopIndex.clamped(to: 0...last)

        let from = (min(current, destination) - stopsBeforeCurrent).atLeast(0)
        let to = max(current, destination + stopsAfterDestination).atMost(last).atMost(from + maxStops - 1)
        // The server caps the list. Past the destination of an exceptionally
        // long route, keep the destination and the latest stops.
        let indices = current > destination && current - from >= maxStops
            ? [destination] + Array(max(current - maxStops + 2, destination + 1)...current)
            : Array(from...to)

        let end = stops[destination]
        let delay = end.predictedArrival.map { $0.epochSeconds - end.scheduledArrival.epochSeconds }
            ?? (journey.vehicle.lastUpdate != nil ? journey.vehicle.scheduleDeviation : nil)
        let eta = end.effectiveArrival.isoString
        let leg = ShareLeg(
            route: route(journey.route, fallbackShortName: journey.vehicle.routeShortName),
            headsign: journey.vehicle.headsign.ifBlank(journey.route.longName),
            board: stops[board].stop.name,
            alight: end.stop.name,
            status: "current",
            // Leaving the board stop: a terminus dwell is not part of the ride.
            departure: stops[board].effectiveDeparture.isoString,
            arrival: eta,
            delaySec: delay,
            stops: indices.map { i in
                ShareStop(
                    name: stops[i].stop.name,
                    scheduled: stops[i].scheduledArrival.isoString,
                    predicted: stops[i].predictedArrival?.isoString,
                    state: i == destination ? "destination" : i == current ? "current" : i < current ? "passed" : "upcoming"
                )
            },
            currentStopIndex: indices.firstIndex(of: current)
        )
        return ShareSnapshot(
            kind: "single",
            updatedAt: now.isoString,
            live: !journey.scheduleOnly,
            phase: phase,
            final: ShareFinal(stopName: end.stop.name, eta: eta, delaySec: delay),
            legs: [leg]
        )
    }

    static func route(_ route: TransitRoute, fallbackShortName: String = "") -> ShareRoute {
        let type = switch route.type {
        case .tram: "TRAM"
        case .metro: "SUBWAY"
        case .rail: route.isTrain ? "RAIL" : "SUBURBAN_RAILWAY"
        case .trolleybus: "TROLLEYBUS"
        case .ferry: "FERRY"
        default: "BUS"
        }
        return ShareRoute(
            short: route.shortName.ifBlank(fallbackShortName).ifBlank("?"),
            color: route.color.nonBlank, textColor: route.textColor.nonBlank, type: type
        )
    }
}

/// The snapshot of a running routine: finished rides, the current one, and the
/// rest of the best plan, with the other ways home as alternatives.
enum RoutineShareSnapshotBuilder {
    private static let maxCandidates = 4
    private static let maxAlternatives = 3

    static func build(
        _ state: RoutineTrackingState, ridingJourney: OnboardJourney?, boardingStopIndex: Int, now: Date
    ) -> ShareSnapshot? {
        let best = state.evaluation?.best
        let done = state.ridden.map { ride in
            ShareLeg(
                route: ShareSnapshotBuilder.route(ride.route), headsign: ride.headsign,
                board: ride.boardName, alight: ride.alightName, status: "done",
                departure: ride.departure?.isoString, arrival: ride.arrival?.isoString,
                delaySec: nil, stops: [], currentStopIndex: nil, stopCount: ride.stopCount
            )
        }
        var riding: ShareSnapshot?
        if case .riding = state.phase, let ridingJourney {
            riding = ShareSnapshotBuilder.single(ridingJourney, boardingStopIndex: boardingStopIndex, now: now)
        }
        var upcoming: [ShareLeg] = []
        if case .arrived = state.phase {} else { upcoming = best?.steps.map(leg) ?? [] }
        let legs = done + (riding?.legs ?? []) + upcoming
        guard !legs.isEmpty else { return nil }

        var final = riding?.final
        if !upcoming.isEmpty, let best { final = ShareFinal(stopName: best.endStop.name, eta: best.arrival.isoString, delaySec: nil) }
        var transfer: ShareTransfer?
        let phase: String
        switch state.phase {
        case .riding: phase = "riding"
        case .locating: phase = "waiting"
        case .approaching(let approaching):
            phase = "waiting"
            transfer = approaching.stops.first.map { ShareTransfer(atStop: $0.name, candidates: candidates(state)) }
        case .waiting(let waiting):
            phase = waiting.transfer ? "transfer" : "waiting"
            transfer = ShareTransfer(atStop: waiting.stop.name, candidates: candidates(state))
            // Just got off where the routine may end: this stop is the end
            // until the rider goes on.
            if waiting.legs.isEmpty && waiting.stayOn != nil {
                final = ShareFinal(stopName: waiting.stop.name, eta: state.ridden.last?.arrival?.isoString, delaySec: nil)
            }
        case .arrived(let stop, let at):
            phase = "arrived"
            final = ShareFinal(stopName: stop.name, eta: at.isoString, delaySec: nil)
        }
        return ShareSnapshot(
            kind: "routine",
            updatedAt: now.isoString,
            live: riding?.live ?? best?.live ?? true,
            phase: phase,
            final: final,
            legs: legs,
            transfer: transfer,
            alternatives: phase == "arrived" ? [] : alternatives(state)
        )
    }

    private static func candidates(_ state: RoutineTrackingState) -> [ShareTransferCandidate] {
        // At a stop only the legs boarding there.
        var legIds: Set<String>?
        if case .waiting(let waiting) = state.phase, !waiting.legs.isEmpty { legIds = Set(waiting.legs.map(\.id)) }
        return state.nextDepartures(legIds).prefix(maxCandidates).map {
            ShareTransferCandidate(route: route($0), departure: $0.departure.isoString, live: $0.live)
        }
    }

    private static func alternatives(_ state: RoutineTrackingState) -> [ShareAlternative] {
        if case .waiting(let waiting) = state.phase, waiting.legs.isEmpty, let stayOn = waiting.stayOn {
            // Riding on to a later end stop of the same trip.
            let route = state.ridden.last?.route.shortName.nonBlank ?? "?"
            return stayOn.legs.distinct { $0.alightStop.stopId }.prefix(maxAlternatives).map {
                ShareAlternative(routeChain: [route], endStop: $0.alightStop.name, eta: nil)
            }
        }
        guard let evaluation = state.evaluation, let best = evaluation.best else { return [] }
        // One line per other end stop: another bus to the same place is noise.
        return evaluation.alternatives
            .filter { $0.endStop.stopId != best.endStop.stopId }
            .sorted { $0.arrival.epochSeconds }
            .distinct { $0.endStop.stopId }
            .prefix(maxAlternatives)
            // The server rejects the whole snapshot over one empty route name.
            .map { ShareAlternative(routeChain: $0.routeChain.map { $0.ifBlank("?") }, endStop: $0.endStop.name, eta: $0.arrival.isoString) }
    }

    private static func route(_ step: BranchStep) -> ShareRoute {
        ShareRoute(short: step.routeShortName.ifBlank("?"), color: step.routeColor?.nonBlank, textColor: nil, type: nil)
    }

    private static func leg(_ step: BranchStep) -> ShareLeg {
        ShareLeg(
            route: route(step), headsign: step.headsign, board: step.boardStop.name, alight: step.alightStop.name,
            status: "upcoming", departure: step.departure.isoString, arrival: step.arrival.isoString,
            delaySec: nil, stops: [], currentStopIndex: nil, stopCount: step.stopCount > 0 ? step.stopCount : nil
        )
    }
}
