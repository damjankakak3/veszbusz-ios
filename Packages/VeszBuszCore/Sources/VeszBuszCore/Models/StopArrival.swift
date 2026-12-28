import Foundation

public enum ArrivalStatus: Sendable, Hashable, Codable {
    case onTime, early, slightDelay, delayed, unknown

    /// Positive seconds are late, negative ones early.
    public init(delaySeconds: Int?) {
        switch delaySeconds {
        case nil: self = .unknown
        case let d? where d < -60: self = .early
        case let d? where d <= 60: self = .onTime
        case let d? where d <= 300: self = .slightDelay
        default: self = .delayed
        }
    }
}

/// One departure from a stop.
public struct StopArrival: Hashable, Sendable, Codable {
    public var tripId: String
    /// The platform it leaves from, where the board is of a whole square.
    public var stopId: String? = nil
    public var routeId: String
    public var routeShortName: String
    public var routeColor: String = "#009EE3"
    public var routeTextColor: String = "#FFFFFF"
    public var headsign: String
    /// When it leaves; it may have stood here for minutes by then.
    public var scheduledArrival: Date
    public var predictedArrival: Date? = nil
    public var delaySeconds: Int? = nil
    public var status: ArrivalStatus = .unknown
    public var vehicleId: String? = nil
    public var stopSequence: Int = 0
    public var wheelchairAccessible: Bool = false
    public var alertIds: [String] = []
    /// Timetable-only departure from the national feed, never live.
    public var scheduled: Bool = false
    /// Rural feed only: seconds into the service day at the boarding stop.
    public var departureSeconds: Int? = nil
    /// "20261006"; nil when unknown.
    public var serviceDate: String? = nil
    public var bikesAllowed: Bool = false
    public var firstDoorBoarding: Bool = false
    /// Part of its way is only served when somebody asked for it beforehand, like the 157 in the evening.
    public var onRequest: Bool? = nil
    /// Said by the departure itself, whatever is known of the vehicle.
    public var airConditioned: Bool? = nil
    /// "0" or "1", the same for every trip of a line that goes this way; FUTÁR only.
    public var directionId: String? = nil

    public var effectiveArrival: Date { predictedArrival ?? scheduledArrival }

    /// From the stop's own times, so the badge always agrees with the clock next to it.
    public var delayMinutes: Int? {
        predictedArrival.map { VeszBuszCore.delayMinutes(seconds: $0.epochSeconds - scheduledArrival.epochSeconds) }
    }

    public var hasPrediction: Bool { predictedArrival != nil }
    public var hasAlerts: Bool { !alertIds.isEmpty }
}

extension StopArrival {
    /// A live departure put together by hand, for previews.
    public init(tripId: String, routeShortName: String, routeColor: String, headsign: String, live time: Date) {
        self.init(
            tripId: tripId, routeId: "", routeShortName: routeShortName, routeColor: routeColor, headsign: headsign,
            scheduledArrival: time, predictedArrival: time, status: .onTime
        )
    }
}

public enum AlertSeverity: Sendable, Hashable, Codable {
    case unknown, noImpact, minor, moderate, severe

    public init(api: String?) {
        switch api?.lowercased() {
        case "noimpact", "no_impact": self = .noImpact
        case "minor": self = .minor
        case "moderate": self = .moderate
        case "severe": self = .severe
        default: self = .unknown
        }
    }
}

public struct ServiceAlert: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var summary: String
    public var description: String = ""
    public var url: String? = nil
    public var severity: AlertSeverity = .unknown
    public var affectedRouteIds: [String] = []
    public var affectedStopIds: [String] = []
    public var activeFrom: Date? = nil
    public var activeTo: Date? = nil
}

/// Departures and service alerts from the same BKK answer.
public struct StopSnapshot: Hashable, Sendable {
    public var arrivals: [StopArrival]
    public var alerts: [ServiceAlert]
    public var refreshAfterMs: Int = 30_000
    /// The stop as FUTÁR describes it, for stops missing from the local database.
    public var stop: TransitStop? = nil
    public var loadedAt = Date()

    public func withinWindow(now: Date, minutesAhead: Int) -> StopSnapshot {
        let end = now.epochSeconds + minutesAhead * 60
        var copy = self
        copy.arrivals = arrivals.filter { $0.effectiveArrival >= now && $0.effectiveArrival.epochSeconds <= end }
        return copy
    }
}
