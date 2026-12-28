import Foundation

/// What was being followed, kept on disk: when iOS ends the app in the middle of it, the next start can offer to go on.
public struct RideMark: Codable, Hashable, Sendable {
    /// "7E", or the routine's name.
    public var name: String
    /// Where the ride goes.
    public var destination: String?
    /// After this there is nothing to go on with.
    public var endsAt: Date
    /// The routine, while it waits for its first vehicle.
    public var routineId: String?
    var tripId = ""
    var vehicleId = ""
    /// Where they get off, when it was chosen.
    var stopId: String?
    var sequence: Int?

    /// Nil when there is nothing to go on with later. A ride by the timetable leaves its word to the phone.
    public init?(ride: OnboardJourney?, routine: RoutineTrackingState?, now: Date) {
        if let ride {
            guard !ride.scheduleOnly, !ride.tripId.isEmpty, let goal = ride.stops[safe: ride.goalIndex] else { return nil }
            name = ride.route.shortName.isEmpty ? ride.vehicle.routeShortName : ride.route.shortName
            destination = ride.destinationStop?.stop.name ?? ride.vehicle.headsign.nonBlank
            endsAt = Self.rounded(goal.effectiveArrival.addingTimeInterval(10 * 60))
            tripId = ride.tripId
            vehicleId = ride.vehicle.vehicleId
            stopId = ride.destinationStop?.stop.id
            sequence = ride.destinationStop?.sequence
        } else if let routine, routine.ridden.isEmpty {
            if case .arrived = routine.phase { return nil }
            name = routine.preset.name
            endsAt = Self.rounded(now.addingTimeInterval(40 * 60))
            routineId = routine.preset.id
        } else {
            return nil
        }
    }

    /// Upwards to ten minutes, so that it is not written anew with every answer.
    private static func rounded(_ date: Date) -> Date { Date(epoch: (date.epochSeconds / 600 + 1) * 600) }

    /// Their stop on the trip as it is now.
    func destinationIndex(in journey: OnboardJourney) -> Int? {
        guard let stopId else { return nil }
        return journey.stops.firstIndex { $0.stop.id == stopId && $0.sequence == sequence } ?? journey.stops.firstIndex { $0.stop.id == stopId }
    }
}

extension AppCore {
    /// Goes on with a ride. False while a routine runs.
    public func resume(_ mark: RideMark) async throws -> Bool {
        guard !routine.isUnderway else { return false }
        let journey = try await vehicles.journey(tripId: mark.tripId, vehicleId: mark.vehicleId, requireVehicle: true, previous: nil)
        guard !routine.isUnderway else { return false }
        if routine.isActive { routine.stop() }
        // Its boarding is in the log already.
        ride.start(journey)
        if let index = mark.destinationIndex(in: journey) { ride.setDestination(index) }
        return true
    }
}
