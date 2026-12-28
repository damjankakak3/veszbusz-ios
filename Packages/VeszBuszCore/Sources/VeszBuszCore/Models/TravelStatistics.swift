import Foundation

/// What the rider's own history adds up to.
public struct TravelStatistics: Hashable, Sendable {
    public var trips = 0
    public var stopsViewed = 0
    public var week = 0
    public var month = 0
    public var year = 0
    public var kilometers = 0
    public var savedCO2Kg = 0
    public var topRoutes: [NamedCount] = []
    public var topStops: [NamedCount] = []
    public var topVehicles: [VehicleCount] = []
    public var routeColors: [String: String] = [:]
    public var rhythm: TravelRhythm?

    public init() {}

    public var isEmpty: Bool { trips == 0 && stopsViewed == 0 }

    private static let averageTripKm = 5.0
    private static let minMeasured = 3

    /// Distance and CO₂ saved against a car. Rides without a measured distance
    /// count as the rider's median ride.
    static func yearly(_ rides: [TripHistoryRow]) -> (km: Double, co2: Double) {
        let measured = rides.compactMap { $0.distanceMeters.flatMap { $0 > 0 ? Double($0) / 1000 : nil } }.sorted()
        let typical = measured.count >= minMeasured ? measured[measured.count / 2] : averageTripKm
        return rides.reduce(into: (0, 0)) { total, ride in
            let km = ride.distanceMeters.flatMap { $0 > 0 ? Double($0) / 1000 : nil } ?? typical
            total.km += km
            total.co2 += km * savedKgPerKm(ride.routeShortName)
        }
    }

    private static func savedKgPerKm(_ route: String?) -> Double {
        let electric = (route ?? "").trimmed.uppercased().matches("^([MHSZG]\\d+[A-Z]?|IC.*|EC.*|RJ.*|IR|SZ|S|EX|EN)$")
        return electric ? 0.13 : 0.11
    }
}

/// When the rider usually travels.
public struct TravelRhythm: Hashable, Sendable {
    /// Monday first.
    public var weekdays: [Int]
    public var peakWeekday: Int
    public var peakHour: Int

    static let minRides = 5

    init?(_ timestampsMs: [Int]) {
        guard timestampsMs.count >= Self.minRides else { return nil }
        weekdays = Array(repeating: 0, count: 7)
        var hours = Array(repeating: 0, count: 24)
        for time in timestampsMs {
            let date = Date(epochMs: time)
            weekdays[Budapest.weekdayIndex(date)] += 1
            hours[Budapest.calendar.component(.hour, from: date)] += 1
        }
        peakWeekday = weekdays.firstIndex(of: weekdays.max() ?? 0) ?? 0
        peakHour = hours.firstIndex(of: hours.max() ?? 0) ?? 0
    }
}

extension Database {
    public func statistics(now: Date = Date()) throws -> TravelStatistics {
        let day = 24 * 3_600_000
        let rides = try boardings(since: now.epochMs - 365 * day)
        let yearly = TravelStatistics.yearly(rides)
        var out = TravelStatistics()
        out.trips = try count(.boarded)
        out.stopsViewed = try count(.viewed)
        out.week = rides.count { $0.timestamp >= now.epochMs - 7 * day }
        out.month = rides.count { $0.timestamp >= now.epochMs - 30 * day }
        out.year = rides.count
        out.kilometers = yearly.km.roundedInt
        out.savedCO2Kg = yearly.co2.roundedInt
        out.topRoutes = try topRoutes()
        out.topStops = try topStops()
        out.topVehicles = try topVehicles()
        out.rhythm = TravelRhythm(rides.map(\.timestamp))
        for name in Set(out.topRoutes.map(\.name) + out.topVehicles.flatMap(\.routeShortNames)) {
            let stop = try anyStop(servingRoute: name)
            let color = stop.flatMap { stop in stop.routeShortNames.firstIndex(of: name).flatMap { stop.routeColors[safe: $0] } }
            out.routeColors[name] = RouteColors.hex(name, api: color)
        }
        return out
    }
}
