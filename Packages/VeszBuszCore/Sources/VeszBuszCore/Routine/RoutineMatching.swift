import Foundation

/// Which part of a saved routine the rider is on, given where they are and
/// what they are riding.
enum RoutineMatching {
    /// Standing this close to a routine stop counts as being at it.
    static let atStopMeters = 150.0
    /// This many stops past the board stop still counts as "just boarded".
    private static let boardingSlackStops = 3

    struct LegMatch: Hashable, Sendable {
        var leg: PresetLeg
        var boardIndex: Int
        var alightIndex: Int
    }

    /// Every leg of the tree, parents before children.
    static func allLegs(_ preset: CommutePreset) -> [PresetLeg] {
        func walk(_ leg: PresetLeg) -> [PresetLeg] { [leg] + leg.next.flatMap(walk) }
        return preset.legs.flatMap(walk)
    }

    /// The other choices made at the same point of the tree.
    static func siblings(_ preset: CommutePreset, of leg: PresetLeg) -> [PresetLeg] {
        func find(_ level: [PresetLeg]) -> [PresetLeg]? {
            if level.contains(where: { $0.id == leg.id }) { return level }
            for child in level { if let found = find(child.next) { return found } }
            return nil
        }
        return (find(preset.legs) ?? []).filter { $0.id != leg.id }
    }

    static func routeAllowed(_ leg: PresetLeg, routeId: String, shortName: String) -> Bool {
        leg.allowedRoutes.contains { $0.matches(routeId: routeId, shortName: shortName) }
    }

    /// Such a vehicle is never "not your routine's", even when the current stop
    /// is waiting for something else.
    static func usesRoute(_ preset: CommutePreset, routeId: String, shortName: String) -> Bool {
        allLegs(preset).contains { routeAllowed($0, routeId: routeId, shortName: shortName) }
    }

    /// Ids a stop saved without coordinates may be cached under. Regional feeds
    /// name a BKK kerb "STOP_123456_1-F01234", the BKK code after the dash.
    static func coordinateLookupIds(_ stopId: String) -> [String] {
        guard !stopId.isBlank else { return [] }
        let code = stopId.afterLast("-", else: "").nonBlank
        return [stopId, code.map { "BKK_\($0)" }].compactMap { $0 }.distinct { $0 }
    }

    /// The routine with missing stop coordinates filled in, from `known` or
    /// from the same-named stop the previous ride gets off at. Without them a
    /// routine standing at the stop believes the rider is somewhere else.
    static func withStopCoordinates(_ preset: CommutePreset, known: [String: PresetStopRef]) -> CommutePreset {
        func placed(_ stop: PresetStopRef, at other: PresetStopRef) -> PresetStopRef {
            var copy = stop
            copy.lat = other.lat
            copy.lon = other.lon
            return copy
        }
        func fill(_ stop: PresetStopRef, sameNamed: PresetStopRef?) -> PresetStopRef {
            if stop.hasCoordinates { return stop }
            if let match = known[stop.stopId], match.hasCoordinates { return placed(stop, at: match) }
            if let sameNamed, sameNamed.hasCoordinates {
                let name = StopMatching.normalizedName(sameNamed.name)
                if !name.isEmpty && name == StopMatching.normalizedName(stop.name) { return placed(stop, at: sameNamed) }
            }
            return stop
        }
        func walk(_ leg: PresetLeg, previousAlight: PresetStopRef?) -> PresetLeg {
            var copy = leg
            copy.alightStop = fill(leg.alightStop, sameNamed: nil)
            copy.boardStop = fill(leg.boardStop, sameNamed: previousAlight)
            copy.next = leg.next.map { walk($0, previousAlight: copy.alightStop) }
            return copy
        }
        var copy = preset
        copy.legs = preset.legs.map { walk($0, previousAlight: nil) }
        copy.startStop = fill(preset.startStop, sameNamed: nil)
        if !copy.startStop.hasCoordinates,
           let board = copy.legs.first(where: { $0.boardStop.stopId == copy.startStop.stopId })?.boardStop {
            copy.startStop = board
        }
        return copy
    }

    /// The routine stop the rider stands at, nearest first, with the legs that
    /// board there. Legs are grouped by stop id, so a second kerb 100 m away
    /// is not mixed in.
    static func legsBoardingNear(
        _ legs: [PresetLeg], lat: Double, lon: Double, radiusMeters: Double = atStopMeters
    ) -> (stop: PresetStopRef, legs: [PresetLeg])? {
        let nearest = legs
            .filter(\.boardStop.hasCoordinates)
            .map { ($0.boardStop, distanceMeters(lat, lon, $0.boardStop.lat, $0.boardStop.lon)) }
            .filter { $0.1 <= radiusMeters }
            .firstMin { $0.1 }
        guard let stop = nearest?.0 else { return nil }
        let atStop = legs.filter { leg in
            let board = leg.boardStop
            return stop.stopId.isBlank || board.stopId.isBlank
                ? StopMatching.isSameStop(board, stop)
                : StopMatching.isSameStopId(stop.stopId, board.stopId)
        }
        return (stop, atStop)
    }

    /// Which leg a vehicle serves for the rider: the board stop at or behind
    /// it, the alight stop ahead. With `boardingNow` it must also be at the
    /// board stop. The leg getting off first wins, the next decision point.
    static func matchLeg(
        _ candidates: [PresetLeg], routeId: String, shortName: String,
        tripStops: [TransitStop], currentIndex: Int, boardingNow: Bool
    ) -> LegMatch? {
        candidates
            .filter { routeAllowed($0, routeId: routeId, shortName: shortName) }
            .compactMap { locate($0, tripStops, currentIndex) }
            .filter { !boardingNow || (-1...boardingSlackStops).contains(currentIndex - $0.boardIndex) }
            .firstMin { $0.alightIndex }
    }

    /// Where a leg boards and gets off on a whole trip, before the ride starts.
    /// `boardIndex` is the call picked by the evaluator, when known.
    static func spanOnTrip(
        _ candidates: [PresetLeg], routeId: String, shortName: String,
        tripStops: [TransitStop], boardIndex: Int? = nil
    ) -> LegMatch? {
        candidates
            .filter { routeAllowed($0, routeId: routeId, shortName: shortName) }
            .compactMap { leg in
                let board = boardIndex.map { index in
                    tripStops[safe: index].map { matches($0, leg.boardStop) } == true ? index : nil
                } ?? tripStops.firstIndex { matches($0, leg.boardStop) }
                guard let board, let alight = alightIndex(leg, tripStops, after: board) else { return nil }
                return LegMatch(leg: leg, boardIndex: board, alightIndex: alight)
            }
            .firstMin { $0.alightIndex }
    }

    /// Later alight options on the same trip for a rider who stays on.
    static func stayOnOptions(
        _ preset: CommutePreset, leg: PresetLeg, routeId: String, shortName: String,
        tripStops: [TransitStop], alightIndex: Int
    ) -> [LegMatch] {
        siblings(preset, of: leg)
            .filter { routeAllowed($0, routeId: routeId, shortName: shortName) }
            .compactMap { locate($0, tripStops, alightIndex) }
            .filter { $0.alightIndex > alightIndex }
            .sorted(on: \.alightIndex)
    }

    private static func locate(_ leg: PresetLeg, _ stops: [TransitStop], _ currentIndex: Int) -> LegMatch? {
        guard let board = stops.indices.last(where: { $0 <= currentIndex + 1 && matches(stops[$0], leg.boardStop) }),
              let alight = alightIndex(leg, stops, after: board), currentIndex < alight else { return nil }
        return LegMatch(leg: leg, boardIndex: board, alightIndex: alight)
    }

    private static func alightIndex(_ leg: PresetLeg, _ stops: [TransitStop], after board: Int) -> Int? {
        stops.indices.dropFirst(board + 1).first { matches(stops[$0], leg.alightStop) }
    }

    static func matches(_ stop: TransitStop, _ ref: PresetStopRef) -> Bool {
        StopMatching.isSameStop(stop.id, stop.name, stop.lat, stop.lon, ref.stopId, ref.name, ref.lat, ref.lon)
    }
}
