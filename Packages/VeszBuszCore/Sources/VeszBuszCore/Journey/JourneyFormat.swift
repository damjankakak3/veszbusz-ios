import Foundation

/// Hungarian formatting for journey figures.
public enum JourneyFormat {
    /// "45 p" under an hour, "1 ó" or "1 ó 36 p" from one hour.
    public static func minutesCompact(_ total: Int) -> String {
        if total < 60 { return "\(total) p" }
        let minutes = total % 60
        return minutes == 0 ? "\(total / 60) ó" : "\(total / 60) ó \(minutes) p"
    }

    /// "45 perc" under an hour, "1 óra 15 perc" from one hour.
    public static func minutes(_ total: Int) -> String {
        if total < 60 { return "\(total) perc" }
        let minutes = total % 60
        return minutes == 0 ? "\(total / 60) óra" : "\(total / 60) óra \(minutes) perc"
    }

    /// Kilometres: one decimal under 10 km, whole numbers above.
    public static func distanceKm(_ meters: Double) -> String {
        let km = meters / 1000
        guard km < 10 else { return "\(km.roundedInt)" }
        let tenths = (km * 10).roundedInt
        return "\(tenths / 10),\(tenths % 10)"
    }

    public static func clock(_ date: Date) -> String { Budapest.clock(date) }
}
