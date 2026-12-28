import Foundation

extension PresetDataSource {
    /// For each first ride of the routine, by the id of its leg, the first of these departures within the
    /// hour that gets the rider to its end. A line alone says too little: both directions and short runs
    /// may leave from the same platform.
    func firstDepartures(for preset: CommutePreset, among arrivals: [StopArrival], now: Date) async -> [String: StopArrival] {
        var found: [String: StopArrival] = [:], tries: [String: Int] = [:]
        let coming = arrivals
            .filter { $0.effectiveArrival >= now && $0.effectiveArrival < now.addingTimeInterval(3_600) }
            .sorted { $0.effectiveArrival < $1.effectiveArrival }
        for arrival in coming where found.count < preset.legs.count {
            let legs = preset.legs.filter { leg in
                found[leg.id] == nil && tries[leg.id, default: 0] < 8 && leg.allowedRoutes.contains { $0.matches(arrival) }
            }
            guard !legs.isEmpty else { continue }
            let times = (try? await tripStopTimes(tripId: arrival.tripId, departureAt: arrival.effectiveArrival, force: false)) ?? []
            for leg in legs {
                tries[leg.id, default: 0] += 1
                // Without its stops there is nothing to say against it.
                if times.isEmpty || times.connect(leg, boarding: arrival.effectiveArrival) { found[leg.id] = arrival }
            }
        }
        return found
    }
}

extension [TripStopTime] {
    /// Does the trip call at the leg's end after this boarding?
    func connect(_ leg: PresetLeg, boarding: Date) -> Bool {
        let board = indices
            .filter { self[$0].matches(leg.boardStop) }
            .min { abs(self[$0].effective.timeIntervalSince(boarding)) < abs(self[$1].effective.timeIntervalSince(boarding)) } ?? 0
        return dropFirst(board + 1).contains { $0.matches(leg.alightStop) }
    }
}
