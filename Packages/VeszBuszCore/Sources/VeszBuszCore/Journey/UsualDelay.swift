import Foundation

/// "Usually N minutes late" figures of one stop, from the backend's collector.
public struct DelayStats: Hashable, Sendable, Decodable {
    public var stopId: String
    public var routes: [String: DelayRouteStats]
}

public struct DelayRouteStats: Hashable, Sendable, Decodable {
    public var shortName: String
    public var buckets: [DelayBucket]
}

public struct DelayBucket: Hashable, Sendable, Decodable {
    public var dayType: String
    public var hour: Int
    public var medianDelaySec: Int
    public var p80DelaySec: Int
    public var lateShare: Double
    public var samples: Int
}

public enum UsualDelay {
    /// Below this many departures a bucket says nothing.
    public static let minSamples = 10
    /// Smaller delays are normal and not worth a line.
    public static let minDelaySeconds = 120

    /// Whole minutes, negative when usually early; nil when there is nothing to say.
    public static func minutes(_ stats: DelayStats, routeId: String, scheduled: Date) -> Int? {
        let hour = Budapest.calendar.component(.hour, from: scheduled)
        let day = dayType(scheduled)
        guard let bucket = stats.routes[routeId]?.buckets.first(where: { $0.dayType == day && $0.hour == hour }),
              bucket.samples >= minSamples, abs(bucket.medianDelaySec) >= minDelaySeconds
        else { return nil }
        // Half away from zero, so early and late runs read the same way.
        let minutes = (Double(abs(bucket.medianDelaySec)) / 60).roundedInt
        return bucket.medianDelaySec < 0 ? -minutes : minutes
    }

    /// Worth showing only while the row has no live prediction of its own: none
    /// yet, or FUTÁR's stand-in that copies the timetable.
    public static func applies(to arrival: StopArrival) -> Bool {
        !arrival.scheduled && (arrival.predictedArrival == nil || arrival.predictedArrival == arrival.scheduledArrival)
    }

    /// "workday", "saturday" or "sunday"; public holidays run Sunday timetables.
    public static func dayType(_ date: Date) -> String {
        let weekday = Budapest.weekdayIndex(date)
        if weekday == 6 || isHoliday(date) { return "sunday" }
        return weekday == 5 ? "saturday" : "workday"
    }

    private static let fixedHolidays: Set<[Int]> = [
        [1, 1], [3, 15], [5, 1], [8, 20], [10, 23], [11, 1], [12, 24], [12, 25], [12, 26],
    ]

    // The same rules as the backend collector (server/delays/daytype.ts).
    private static func isHoliday(_ date: Date) -> Bool {
        let calendar = Budapest.calendar
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return false }
        if fixedHolidays.contains([month, day]) { return true }
        let easter = easterSunday(year)
        guard let easterDate = calendar.date(from: DateComponents(year: year, month: easter.month, day: easter.day)),
              let offset = calendar.dateComponents([.day], from: easterDate, to: calendar.startOfDay(for: date)).day
        else { return false }
        return offset == -2 || offset == 1 || offset == 50 // Good Friday, Easter Monday, Whit Monday
    }

    private static func easterSunday(_ y: Int) -> (month: Int, day: Int) {
        let a = y % 19, b = y / 100, c = y % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let n = h + l - 7 * m + 114
        return (n / 31, n % 31 + 1)
    }
}
