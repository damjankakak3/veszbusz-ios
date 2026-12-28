import Foundation

/// Both sources name a train by its number: FUTÁR as `BKK_<number>_<variant>`,
/// the extended source as "875 BALATON InterCity".
public enum TrainNumbers {
    public static func fromBkkTripId(_ tripId: String) -> String? {
        tripId.trimmed.firstMatch("^BKK_(\\d{2,6})_\\d+$")?[1]
    }

    public static func fromName(_ tripShortName: String?) -> String? {
        tripShortName?.trimmed.firstMatch("^(\\d{2,6})(?:\\s|$)")?[1]
    }

    public static func nameWithoutNumber(_ tripShortName: String?) -> String {
        guard let name = tripShortName?.trimmed else { return "" }
        return fromName(name).map { String(name.dropFirst($0.count)).trimmed } ?? name
    }

    /// FUTÁR appends a digit to some numbers: BKK_27423_39 runs as train 2742.
    public static func sameTrain(_ futarNumber: String, _ number: String?) -> Bool {
        guard let number else { return false }
        return futarNumber == number || (futarNumber.count == number.count + 1 && futarNumber.hasPrefix(number))
    }
}

/// Trips only the extended source knows get ids of their own,
/// `x2:<trip id>@<YYYYMMDD>`, so nothing mistakes them for a FUTÁR trip.
public enum SecondaryTripId {
    private static let prefix = "x2:"

    public static func make(_ sourceTripId: String, serviceDate: String) -> String { "\(prefix)\(sourceTripId)@\(serviceDate)" }

    public static func isSecondary(_ tripId: String) -> Bool { tripId.hasPrefix(prefix) }

    public static func parse(_ tripId: String) -> (tripId: String, serviceDate: String)? {
        guard isSecondary(tripId) else { return nil }
        let body = tripId.dropFirst(prefix.count)
        guard let at = body.lastIndex(of: "@"), at > body.startIndex else { return nil }
        let date = body[body.index(after: at)...]
        return date.isEmpty ? nil : (String(body[..<at]), String(date))
    }
}

public enum TrainStopState: Sendable, Hashable { case passed, current, upcoming }

/// A call of the train on its details screen.
public struct TrainStopRow: Hashable, Sendable {
    public var stopId: String
    public var name: String
    public var scheduled: Date?
    /// Nil when only the timetable is known.
    public var predicted: Date?
    public var state: TrainStopState
    /// Outside FUTÁR's coverage: timetable only, from the extended source.
    public var isExtension: Bool = false

    /// UIC country code other than 55.
    public var isAbroad: Bool { isExtension && !TrainStopMerge.stationKey(stopId).hasPrefix("0055") }

    public var delaySeconds: Int? {
        guard let scheduled, let predicted else { return nil }
        return predicted.epochSeconds - scheduled.epochSeconds
    }
}

/// The stop a train stands in or, while `approaching`, heads for.
struct TrainPlace: Hashable, Sendable {
    var stop: Int
    var approaching: Bool

    init(stop: Int, approaching: Bool) {
        self.stop = stop
        self.approaching = approaching && stop > 0
    }

    var lastReached: Int { approaching ? stop - 1 : stop }
}

public enum TrainStopMerge {
    /// The UIC code shared by `BKK_005505074_0` and `1:005505074_0`.
    public static func stationKey(_ stopId: String) -> String {
        stopId.afterLast(":", else: stopId).removingPrefix("BKK_").before("_")
    }

    /// FUTÁR's stops, kept as they are, extended with the other source's stops
    /// before and after them. `currentIndex` is the stop that source has the
    /// train at, or saw it leave last.
    public static func extend(_ primary: [TrainStopRow], with secondary: [TrainStopRow], currentIndex: Int? = nil) -> [TrainStopRow] {
        guard let first = primary.first, let last = primary.last,
              let start = secondary.firstIndex(where: { stationKey($0.stopId) == stationKey(first.stopId) }),
              let end = secondary.lastIndex(where: { stationKey($0.stopId) == stationKey(last.stopId) }),
              end >= start else { return primary }
        let started = primary.contains { $0.state != .upcoming }
        func row(_ index: Int) -> TrainStopRow {
            var copy = secondary[index]
            copy.isExtension = true
            if let currentIndex {
                copy.state = index < currentIndex ? .passed : index == currentIndex ? .current : .upcoming
            } else {
                copy.state = index < start && started ? .passed : .upcoming
            }
            return copy
        }
        // Past the last Hungarian stop the whole primary part is behind.
        let middle = (currentIndex ?? 0) > end ? withStates(primary, currentIndex: primary.count) : primary
        return (0..<start).map(row) + middle + ((end + 1)..<secondary.count).map(row)
    }

    /// The first stop the train has not left yet, by the clock.
    public static func currentIndex(_ stops: [TrainStopRow], now: Date) -> Int? {
        guard !stops.isEmpty else { return nil }
        return stops.firstIndex { ($0.predicted ?? $0.scheduled).map { $0 >= now } ?? false } ?? stops.lastIndex
    }

    public static func withStates(_ stops: [TrainStopRow], currentIndex: Int?) -> [TrainStopRow] {
        stops.enumerated().map { index, stop in
            var copy = stop
            copy.state = currentIndex.map { index < $0 ? .passed : index == $0 ? .current : .upcoming } ?? .upcoming
            return copy
        }
    }
}

/// Everything the train details screen shows below its header.
public struct TrainDetail: Hashable, Sendable {
    public var stops: [TrainStopRow]
    /// The stop it stands in, or the one it heads for while `approachesStop`.
    public var currentStopName: String?
    public var approachesStop = false
    public var delaySeconds: Int?
    public var extras: TrainExtras? = nil
    public var alerts: [String] = []
    /// "875 BALATON InterCity"
    public var trainName: String? = nil
}
