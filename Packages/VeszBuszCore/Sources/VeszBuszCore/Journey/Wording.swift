import Foundation

/// How times are said on the routine and planner screens.
public enum Wording {
    /// Rounded to the nearest minute, never negative.
    public static func minutes(from now: Date, to date: Date) -> Int {
        Int(((date.timeIntervalSince(now) + 30) / 60).rounded(.down)).atLeast(0)
    }

    public static func duration(seconds: Int) -> String { JourneyFormat.minutes((seconds + 30) / 60) }

    /// "most", "7 perc múlva".
    public static func lead(_ minutes: Int) -> String { minutes <= 0 ? "most" : "\(JourneyFormat.minutes(minutes)) múlva" }

    /// "most", "7 perc", "1 ó 15 p".
    public static func leadShort(_ minutes: Int) -> String {
        minutes <= 0 ? "most" : minutes < 60 ? JourneyFormat.minutes(minutes) : JourneyFormat.minutesCompact(minutes)
    }

    /// A scheduled time that has passed says "késhet", not "most": nobody knows
    /// whether that bus has left. A pinned plan stays on screen for longer, so
    /// after a while it says "elindult".
    public static func departure(_ date: Date, now: Date, live: Bool, short: Bool = false) -> String {
        if now.timeIntervalSince(date) > (live ? 90 : 900) { return "elindult" }
        if date < now && !live { return "késhet" }
        let left = minutes(from: now, to: date)
        return short ? leadShort(left) : lead(left)
    }

    /// Said of a line that serves part of its way only when asked.
    public static let onRequest = "lehet, hogy csak előre kérve megy végig."

    /// "az" before one, five, fifty-something and a thousand; "a" before the rest.
    public static func article(_ number: Int) -> String {
        let digits = String(number)
        return digits.hasPrefix("5") || (digits.hasPrefix("1") && digits.count % 3 == 1) ? "az" : "a"
    }

    /// "épp most", "40 másodperce", "3 perce", "régen".
    public static func age(seconds: Int) -> String {
        switch seconds {
        case ..<5: "épp most"
        case ..<60: "\(seconds) másodperce"
        case ..<3600: "\(seconds / 60) perce"
        default: "régen"
        }
    }
}

extension Wording {
    /// "ma 04:30", "holnap 23:00", "december 28. 04:30".
    static func moment(_ date: Date, now: Date) -> String {
        let calendar = Budapest.calendar
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let day = switch days {
        case 0: "ma"
        case 1: "holnap"
        default: "\(Budapest.months[calendar.component(.month, from: date) - 1]) \(calendar.component(.day, from: date))."
        }
        return "\(day) \(Budapest.clock(date))"
    }

    /// How long an alert holds: "ma 04:30-ig", or both ends while it is yet to
    /// begin. Nil for an open end, which FUTÁR also writes as a far-off date.
    public static func validity(from: Date?, to: Date?, now: Date) -> String? {
        let end = to.flatMap { $0 > now && $0.timeIntervalSince(now) < 90 * 86_400 ? moment($0, now: now) + "-ig" : nil }
        guard let from, from > now else { return end }
        return "Kezdete: \(moment(from, now: now))" + (end.map { ", tart \($0)" } ?? "")
    }
}

/// When to set off for a planned route.
public enum DepartureHint: Hashable, Sendable {
    case gone, now, later
    case inMinutes(Int)
    /// The walk should have started, but the vehicle can still be caught.
    case boarding(Int)

    public init(start: Date, now: Date, boarding: Date?) {
        let seconds = start.epochSeconds - now.epochSeconds
        switch seconds {
        case ..<(-60):
            if let toBoarding = boarding.map({ $0.epochSeconds - now.epochSeconds }), toBoarding >= -60 {
                self = .boarding(toBoarding.atLeast(0) / 60)
            } else {
                self = .gone
            }
        case ..<60: self = .now
        case ..<3600: self = .inMinutes(seconds / 60)
        default: self = .later
        }
    }
}
