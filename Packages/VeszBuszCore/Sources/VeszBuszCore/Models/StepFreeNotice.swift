import Foundation

/// "Pillangó utca állomás akadálymentesen nem érhető el": BKK ties a broken lift
/// to the whole line, but it only matters to those who get on or off there.
public enum StepFreeNotice {
    /// Whether the alert says something to a traveller who uses only these stops. True for every other kind of alert.
    public static func concerns(_ summary: String, stops: [String]) -> Bool {
        guard let match = summary.firstMatch(of: /^(.+?) (?:állomás|megálló)(?:o?k)? akadálymentesen nem érhetők? el/.ignoresCase()) else { return true }
        let place = plain(String(match.1))
        return stops.contains { name in
            let stop = plain(name)
            return !stop.isEmpty && (stop.contains(place) || place.contains(stop))
        }
    }

    /// The same station is "Örs vezér tere", "Örs vezér tere M+H" and "Budapest, Örs vezér tere".
    static func plain(_ name: String) -> String {
        StopMatching.normalizedName(name).replacing(/( m)?( h)?$/, with: "")
    }
}

extension PlannedItinerary {
    /// Without the broken lifts of stations it only passes.
    var withoutPassedLifts: PlannedItinerary {
        let used: [String] = transitLegs.flatMap { [$0.from.name, $0.to.name] }
        var copy = self
        copy.alertSummaries.removeAll { !StepFreeNotice.concerns($0, stops: used) }
        copy.alertCount -= alertSummaries.count - copy.alertSummaries.count
        return copy
    }
}

extension OnboardJourney {
    /// Its alerts, without the broken lifts of stations where nobody gets off any more.
    public var alertsAhead: [ServiceAlert] {
        let ahead = destinationStop.map { [$0] } ?? Array(stops.dropFirst(currentStopIndex))
        return alerts.filter { StepFreeNotice.concerns($0.summary, stops: ahead.map(\.stop.name)) }
    }
}
