import Foundation

/// A MÁV train running right now.
public struct ActiveTrain: Hashable, Sendable, Identifiable {
    public var vehicle: TrackedVehicle
    /// Line ends for S/G/Z lines, the category otherwise.
    public var routeDescription: String = ""
    public var model: String? = nil
    /// "20261006"
    public var serviceDate: String? = nil
    /// The number both data sources share.
    public var trainNumber: String?

    public init(
        vehicle: TrackedVehicle, routeDescription: String = "", model: String? = nil,
        serviceDate: String? = nil, trainNumber: String? = nil
    ) {
        self.vehicle = vehicle
        self.routeDescription = routeDescription
        self.model = model
        self.serviceDate = serviceDate
        self.trainNumber = trainNumber ?? TrainNumbers.fromBkkTripId(vehicle.tripId)
    }

    public var id: String { vehicle.tripId }
    /// Found only by the extended search.
    public var isSecondary: Bool { SecondaryTripId.isSecondary(vehicle.tripId) }
    public var shortName: String { vehicle.routeShortName }
    public var group: TrainGroup { TrainCatalog.group(shortName) }
    public var categoryName: String { TrainCatalog.categoryName(shortName) }

    /// A running number that reads like one ("815 011"), not a 12-digit UIC number.
    public var readablePlate: String? {
        vehicle.licensePlate?.trimmed.nonBlank.flatMap { $0.contains(" ") ? $0 : nil }
    }
}

/// What trip details add: where it started, how late it runs, where it calls.
public struct TrainTripInfo: Hashable, Sendable {
    public var originName: String?
    public var delaySeconds: Int?
    public var stopNames: [String]
}

/// A train's call at the station the rider searched for.
public struct StationCall: Hashable, Sendable {
    public var stationName: String
    public var time: Date
    public var delaySeconds: Int?
    public var passed: Bool
}

public struct StationFilter: Hashable, Sendable {
    public var stationName: String
    /// Query words the station name stands for.
    public var tokens: Set<String>
    /// By trip id.
    public var calls: [String: StationCall]

    public init(stationName: String, tokens: Set<String>, calls: [String: StationCall]) {
        self.stationName = stationName
        self.tokens = tokens
        self.calls = calls
    }
}

public struct TrainRow: Hashable, Sendable, Identifiable {
    public var train: ActiveTrain
    public var info: TrainTripInfo?
    public var distanceMeters: Double?
    public var stationCall: StationCall?
    public var extras: TrainExtras? = nil

    public var id: String { train.id }
    public var vehicle: TrackedVehicle { train.vehicle }
    public var originName: String? { info?.originName ?? train.vehicle.originStopName }
    public var delaySeconds: Int? { stationCall?.delaySeconds ?? info?.delaySeconds }
    public var isNear: Bool { distanceMeters.map { $0 <= TrainListFilter.nearRadiusMeters } ?? false }
}

/// One call of a trip, for `TrainListFilter.currentDelaySeconds`.
public struct TrainCallTime: Hashable, Sendable {
    public var sequence: Int
    public var scheduled: Date?
    public var predicted: Date?
}

public enum TrainListFilter {
    /// Likely the one the rider is on or about to board.
    public static let nearRadiusMeters = 1_500.0

    public static func rows(
        _ trains: [ActiveTrain], query: String, group: TrainGroup?, info: [String: TrainTripInfo],
        station: StationFilter?, user: GeoPt?, extras: [String: TrainExtras] = [:]
    ) -> [TrainRow] {
        let tokens = TrainCatalog.searchTokens(query)
        return trains
            .filter { group == nil || $0.group == group }
            .compactMap { train -> TrainRow? in
                let tripInfo = info[train.id]
                let call = station?.calls[train.id]
                let matches = tokens.allSatisfy { token in
                    matchesToken(train, tripInfo, token) || (call != nil && station?.tokens.contains(token) == true)
                }
                guard matches else { return nil }
                let distance = train.vehicle.hasValidLocation
                    ? user.map { train.vehicle.distance(fromLat: $0.lat, lon: $0.lon) } : nil
                return TrainRow(
                    train: train, info: tripInfo, distanceMeters: distance, stationCall: call,
                    extras: train.trainNumber.flatMap { extras[$0] }
                )
            }
            .stableSorted { a, b in order(a, b, byStation: station != nil, byDistance: user != nil) }
    }

    private static func order(_ a: TrainRow, _ b: TrainRow, byStation: Bool, byDistance: Bool) -> Bool? {
        if byStation {
            // Still due at the station by time, then those that left, latest first.
            func state(_ row: TrainRow) -> Int { row.stationCall.map { $0.passed ? 1 : 0 } ?? 2 }
            if state(a) != state(b) { return state(a) < state(b) }
            if let x = a.stationCall, let y = b.stationCall, x.time != y.time {
                return x.passed ? x.time > y.time : x.time < y.time
            }
        }
        if byDistance {
            let x = a.distanceMeters ?? .infinity, y = b.distanceMeters ?? .infinity
            if x != y { return x < y }
        }
        if a.train.group != b.train.group { return a.train.group.rawValue < b.train.group.rawValue }
        if a.train.shortName != b.train.shortName { return a.train.shortName < b.train.shortName }
        return a.vehicle.headsign == b.vehicle.headsign ? nil : a.vehicle.headsign < b.vehicle.headsign
    }

    /// Short tokens ("ic", "s7") match line codes only, longer ones the start of
    /// any word: category, destination, origin, calling points, rolling stock.
    public static func matchesToken(_ train: ActiveTrain, _ info: TrainTripInfo?, _ token: String) -> Bool {
        if train.shortName.folded.hasPrefix(token) { return true }
        if token.count >= 3, token.allSatisfy(\.isNumber), train.trainNumber?.hasPrefix(token) == true { return true }
        guard token.count > 2 else { return false }
        let fields: [String?] = [
            train.categoryName, train.group.name, train.routeDescription, train.vehicle.headsign,
            train.vehicle.originStopName, info?.originName, train.vehicle.closestStopName, train.model,
        ]
        return (fields.compactMap { $0 } + (info?.stopNames ?? [])).contains { field in
            WordCache.shared.words(field).contains { $0.hasPrefix(token) }
        }
    }

    /// Delay at the first call still ahead: the one the vehicle reports, or
    /// else the first not yet due.
    public static func currentDelaySeconds(_ calls: [TrainCallTime], vehicleStopSequence: Int?, now: Date) -> Int? {
        let call = vehicleStopSequence.flatMap { sequence in calls.first { $0.sequence == sequence } }
            ?? calls.first { ($0.predicted ?? $0.scheduled).map { $0 >= now } ?? false }
        guard let scheduled = call?.scheduled, let predicted = call?.predicted else { return nil }
        return predicted.epochSeconds - scheduled.epochSeconds
    }
}

/// The list filter asks for the same names for every train on every keystroke.
private final class WordCache: @unchecked Sendable {
    static let shared = WordCache()
    private let lock = NSLock()
    private var cache: [String: [String]] = [:]

    func words(_ text: String) -> [String] {
        lock.withLock {
            if let known = cache[text] { return known }
            if cache.count >= 4_000 { cache = [:] }
            let words = text.folded.asciiWords
            cache[text] = words
            return words
        }
    }
}
