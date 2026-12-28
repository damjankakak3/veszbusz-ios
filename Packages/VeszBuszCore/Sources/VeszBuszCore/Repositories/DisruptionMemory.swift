import Foundation

/// What the rider has been told about trouble at the favourite stops, so that nothing is said twice.
public struct DisruptionMemory: Codable, Hashable, Sendable {
    /// When each alert was last there.
    private var seen: [String: Date] = [:]
    /// The stops that have answered before. A first answer only tells what is known already.
    private var known: Set<String> = []
    /// Where the next round goes on.
    private var next = 0

    private static let keptSeconds = 14 * 86_400.0

    public init() {}

    /// The stops to ask now, at most `size` of them: the background leaves time for a few, and the others get their turn later.
    public mutating func round(_ favorites: [String], size: Int, now: Date) -> [String] {
        seen = seen.filter { now.timeIntervalSince($0.value) < Self.keptSeconds }
        known.formIntersection(favorites)
        guard favorites.count > size else {
            next = 0
            return learnedFirst(favorites)
        }
        let start = next % favorites.count
        next = (start + size) % favorites.count
        return learnedFirst((start..<start + size).map { favorites[$0 % favorites.count] })
    }

    /// Or a new stop would take in what is also new at one that may tell.
    private func learnedFirst(_ stops: [String]) -> [String] { stops.filter(known.contains) + stops.filter { !known.contains($0) } }

    /// Takes note of all of them; those the rider has not heard of yet.
    public mutating func news(at stop: String, _ alerts: [String], now: Date) -> Set<String> {
        let news = known.contains(stop) ? Set(alerts.filter { seen[$0] == nil }) : []
        known.insert(stop)
        for alert in alerts { seen[alert] = now }
        return news
    }

    /// Nobody is woken for a diversion.
    public static func isNight(_ date: Date) -> Bool {
        let hour = Budapest.calendar.component(.hour, from: date)
        return hour >= 22 || hour < 6
    }
}
