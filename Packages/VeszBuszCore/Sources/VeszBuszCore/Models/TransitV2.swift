import Foundation

// Timetable-only data for places outside Budapest. Kept apart from the live
// BKK models so the two never blur on screen.

public enum TransitV2DataType: Sendable, Hashable { case realtime, scheduled, unsupported }

public struct TransitV2Stop: Hashable, Sendable {
    public var globalStopId: String
    public var name: String
    public var city: String
    public var lat: Double
    public var lon: Double
    public var routeShortNames: [String]
    public var operatorName: String
}

public struct TransitV2Departure: Hashable, Sendable {
    public var routeShortName: String
    public var headsign: String
    public var departureEpochMs: Int?
    public var isRealtime: Bool
    public var tripId: String
    /// Seconds into the service day at the boarding stop.
    public var departureSeconds: Int?
}

public struct TransitV2TripStop: Hashable, Sendable {
    public var seq: Int
    public var stopId: String
    public var name: String
    public var lat: Double
    public var lon: Double
    public var departureSeconds: Int
}

public struct TransitV2Arrivals: Hashable, Sendable {
    public var stopName: String
    public var dataType: TransitV2DataType
    public var sourceLabel: String
    /// Ready-to-show Hungarian text from the backend.
    public var warning: String?
    public var departures: [TransitV2Departure]

    /// The same departures in the shared model, always marked as timetable-only.
    public var stopArrivals: [StopArrival] {
        departures.enumerated().compactMap { index, dep in
            guard let ms = dep.departureEpochMs else { return nil }
            return StopArrival(
                tripId: dep.tripId.ifBlank("v2_\(index)_\(ms)"),
                routeId: "",
                routeShortName: dep.routeShortName,
                routeColor: "#64748B",
                routeTextColor: "#FFFFFF",
                headsign: dep.headsign,
                scheduledArrival: Date(epochMs: ms),
                scheduled: true,
                departureSeconds: dep.departureSeconds
            )
        }
    }
}

/// How to show a timetable departure: minutes when it is near, a clock time
/// with a day label when it is not.
public struct ScheduledTiming: Hashable, Sendable {
    public var value: String
    public var unit: String?
    public var isClock: Bool

    private static let relativeMaxMinutes = 90

    public init(value: String, unit: String? = nil, isClock: Bool) {
        self.value = value
        self.unit = unit
        self.isClock = isClock
    }

    public init(departure: Date, now: Date) {
        let minutes = ((departure.timeIntervalSince1970 - now.timeIntervalSince1970) / 60).roundedInt.atLeast(0)
        if minutes <= Self.relativeMaxMinutes {
            self.init(value: "\(minutes)", unit: "perc", isClock: false)
            return
        }
        let calendar = Budapest.calendar
        let day: String
        if calendar.isDate(departure, inSameDayAs: now) {
            day = "ma"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(departure, inSameDayAs: tomorrow) {
            day = "holnap"
        } else {
            day = Budapest.weekdays[Budapest.weekdayIndex(departure)]
        }
        self.init(value: Budapest.clock(departure), unit: day, isClock: true)
    }

    /// "holnap" or a weekday where the time alone would be taken for today's.
    public var otherDay: String? { isClock && unit != "ma" ? unit : nil }
}
