import Foundation

extension Date {
    public init(epoch seconds: Int) { self.init(timeIntervalSince1970: Double(seconds)) }

    public init(epochMs: Int) { self.init(timeIntervalSince1970: Double(epochMs) / 1000) }

    /// Whole seconds since 1970.
    public var epochSeconds: Int { Int(timeIntervalSince1970.rounded(.down)) }

    public var epochMs: Int { Int((timeIntervalSince1970 * 1000).rounded()) }

    /// "2026-10-06T12:00:00Z"; milliseconds only when there are any.
    public var isoString: String {
        let whole = epochMs % 1000 == 0
        return Date(epochMs: epochMs).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: !whole))
    }

    public init?(iso: String?) {
        guard let iso else { return nil }
        if let date = try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains("."))) {
            self = date
        } else {
            return nil
        }
    }
}

/// Calendar arithmetic in Budapest time, which every timetable uses.
public enum Budapest {
    public static let timeZone = TimeZone(identifier: "Europe/Budapest") ?? .gmt

    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "hu_HU")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    public static let weekdays = ["hétfő", "kedd", "szerda", "csütörtök", "péntek", "szombat", "vasárnap"]
    public static let months = [
        "január", "február", "március", "április", "május", "június",
        "július", "augusztus", "szeptember", "október", "november", "december",
    ]

    /// "19:35"
    public static func clock(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return twoDigits(parts.hour ?? 0) + ":" + twoDigits(parts.minute ?? 0)
    }

    /// GTFS service date, "20261006".
    public static func serviceDate(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)" + twoDigits(parts.month ?? 0) + twoDigits(parts.day ?? 0)
    }

    /// The same time a day earlier, also when the clocks change in between.
    public static func previousDay(_ date: Date) -> Date { calendar.date(byAdding: .day, value: -1, to: date) ?? date }

    /// 0 is Monday.
    public static func weekdayIndex(_ date: Date) -> Int { (calendar.component(.weekday, from: date) + 5) % 7 }

    public static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
}
