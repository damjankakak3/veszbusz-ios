import Foundation

public enum JourneyStopStatus: Sendable, Hashable, Codable { case passed, current, upcoming, destination }

public struct JourneyStop: Hashable, Sendable, Codable {
    public var stop: TransitStop
    public var sequence: Int
    public var scheduledArrival: Date
    public var predictedArrival: Date? = nil
    public var status: JourneyStopStatus = .upcoming
    /// Nil means the same as the arrival.
    public var plannedDeparture: Date? = nil
    public var predictedDeparture: Date? = nil
    /// Outside FUTÁR's coverage (a train's stretch abroad).
    public var isExtension: Bool = false
    /// False where one can only get on.
    public var dropOffAllowed: Bool? = nil

    public var scheduledDeparture: Date { plannedDeparture ?? scheduledArrival }
    public var effectiveArrival: Date { predictedArrival ?? scheduledArrival }

    public var effectiveDeparture: Date {
        predictedDeparture
            ?? predictedArrival.map { scheduledDeparture.addingTimeInterval($0.timeIntervalSince(scheduledArrival)) }
            ?? scheduledDeparture
    }
}

/// The journey being followed.
public struct OnboardJourney: Hashable, Sendable, Codable {
    public var vehicle: TrackedVehicle
    public var route: TransitRoute
    public var tripId: String
    public var stops: [JourneyStop]
    /// The stop last passed, or the one the vehicle is at.
    public var currentStopIndex: Int
    public var destinationStopIndex: Int? = nil
    public var estimatedArrivalAtDestination: Date? = nil
    public var alerts: [ServiceAlert] = []
    public var encodedPolyline: String? = nil
    /// No live vehicle: position and times follow the timetable, corrected by the phone.
    public var scheduleOnly: Bool = false
    /// The service date of this run, once known.
    public var serviceDay: String? = nil
    /// Part of its way is only served when somebody asked for it beforehand.
    public var onRequest: Bool? = nil

    public var currentStop: JourneyStop? { stops[safe: currentStopIndex] }
    public var nextStop: JourneyStop? { stops[safe: currentStopIndex + 1] }
    public var destinationStop: JourneyStop? { destinationStopIndex.flatMap { stops[safe: $0] } }
    public var upcomingStops: [JourneyStop] { Array(stops.dropFirst(currentStopIndex + 1)) }

    /// Between two stops rather than standing in one.
    public var isUnderway: Bool { vehicle.approachesStop && nextStop != nil }

    /// Where the ride ends: the destination, or the terminus when there is none
    /// or it is behind already.
    public var goalIndex: Int { destinationStopIndex.flatMap { $0 >= currentStopIndex ? $0 : nil } ?? stops.lastIndex }

    public var stopsRemaining: Int {
        destinationStopIndex.map { $0 - currentStopIndex } ?? (stops.count - currentStopIndex - 1)
    }

    public var hasArrived: Bool { destinationStopIndex.map { currentStopIndex >= $0 } ?? false }

    /// FUTÁR puts a vehicle it knows nothing of on time where the timetable says. A real one is never to the second at every
    /// stop ahead, unless it still waits at its first one. `before`: the last stop alone proves nothing, but does not disprove it either.
    func isMadeUp(before: Bool) -> Bool {
        let ahead = stops.dropFirst(currentStopIndex + 1)
        guard !scheduleOnly, currentStopIndex > 0, ahead.count >= 2 || (before && !ahead.isEmpty) else { return before && !scheduleOnly }
        return ahead.allSatisfy { $0.predictedArrival == $0.scheduledArrival }
    }

    /// Takes over the stop a feed names. While the vehicle is still on its way
    /// there, the one behind it is the current stop. A stop once reached stays
    /// reached, and so does one whose arrival is well past when the vehicle is
    /// close or it is the terminus: a vehicle often parks short of that.
    mutating func place(at reported: Int, approaching: Bool, reached: Int?, now: Date) {
        let overdue = stops[safe: reported].map { stop in
            let isLate = stop.predictedArrival.map { now.timeIntervalSince($0) > 30 } ?? false
            return isLate && (reported == stops.lastIndex || vehicle.distance(fromLat: stop.stop.lat, lon: stop.stop.lon) <= 300)
        } ?? false
        vehicle.approachesStop = approaching && reported > 0 && reported != reached && !overdue
        currentStopIndex = vehicle.approachesStop ? reported - 1 : reported
    }

    /// The journey heading to stop `index`, with every stop's status and the
    /// arrival worked out again.
    public func settingDestination(_ index: Int?) -> OnboardJourney {
        var copy = self
        copy.destinationStopIndex = index
        for i in copy.stops.indices {
            copy.stops[i].status = i < currentStopIndex ? .passed
                : i == currentStopIndex ? .current : i == index ? .destination : .upcoming
        }
        copy.estimatedArrivalAtDestination = copy.destinationStop?.effectiveArrival
        return copy
    }
}

/// A phone position sent to BKK's onboard matcher.
public struct OnboardPositionSample: Hashable, Sendable {
    public var lat: Double
    public var lon: Double
    public var timestamp: Int
    public var accuracyMeters: Double? = nil
    public var speedMetersPerSecond: Double? = nil
}
