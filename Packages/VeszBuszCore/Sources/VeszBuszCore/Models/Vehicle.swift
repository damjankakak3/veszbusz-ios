import Foundation

public enum RouteType: String, Sendable, Hashable, Codable {
    case tram, metro, rail, bus, ferry, cableTram, aerialLift, funicular, trolleybus, monorail

    /// Plain GTFS codes and the extended ones FUTÁR mixes in.
    public init(gtfs: Int) {
        switch gtfs {
        case 0, 900: self = .tram
        case 1, 400: self = .metro
        case 2, 109: self = .rail
        case 4: self = .ferry
        case 5: self = .cableTram
        case 6: self = .aerialLift
        case 7: self = .funicular
        case 11, 800: self = .trolleybus
        case 12: self = .monorail
        default: self = .bus
        }
    }

    public init(api: String?) {
        guard let api else { self = .bus; return }
        if let code = Int(api) { self.init(gtfs: code); return }
        switch api.uppercased() {
        case "TRAM": self = .tram
        case "METRO", "SUBWAY": self = .metro
        case "RAIL", "SUBURBAN_RAILWAY": self = .rail
        case "FERRY": self = .ferry
        case "CABLE_TRAM", "CABLE_CAR": self = .cableTram
        case "GONDOLA", "AERIAL_LIFT": self = .aerialLift
        case "FUNICULAR": self = .funicular
        case "TROLLEYBUS": self = .trolleybus
        case "MONORAIL": self = .monorail
        default: self = .bus // COACH is a Volán regional line
        }
    }
}

/// MÁV trains only. HÉV is rail too, but BKK runs it. Without an agency the
/// name decides: no MÁV category starts with H.
public func isTrainRoute(type: RouteType, agencyId: String, shortName: String) -> Bool {
    guard type == .rail else { return false }
    if !agencyId.isBlank { return agencyId.equalsIgnoringCase("BKK_MAV") }
    return !shortName.trimmed.uppercased().hasPrefix("H")
}

public struct TransitRoute: Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var shortName: String
    public var longName: String = ""
    public var description: String = ""
    public var color: String = "#009EE3"
    public var textColor: String = "#FFFFFF"
    public var type: RouteType = .bus
    public var agencyId: String = ""

    public init(
        id: String,
        shortName: String,
        longName: String = "",
        description: String = "",
        color: String = "#009EE3",
        textColor: String = "#FFFFFF",
        type: RouteType = .bus,
        agencyId: String = ""
    ) {
        self.id = id
        self.shortName = shortName
        self.longName = longName
        self.description = description
        self.color = color
        self.textColor = textColor
        self.type = type
        self.agencyId = agencyId
    }

    public var isTrain: Bool { isTrainRoute(type: type, agencyId: agencyId, shortName: shortName) }
}

public enum VehiclePhase: Sendable, Hashable, Codable {
    case atBase, deadheadBefore, layoverBefore, inProgress, layoverDuring, deadheadAfter, atDestination, unknown

    public init(api: String?) {
        switch api?.lowercased() {
        case "at_base": self = .atBase
        case "deadhead_before": self = .deadheadBefore
        case "layover_before": self = .layoverBefore
        case "in_progress": self = .inProgress
        case "layover_during": self = .layoverDuring
        case "deadhead_after": self = .deadheadAfter
        case "at_destination": self = .atDestination
        default: self = .unknown
        }
    }
}

public enum VehicleStatus: Sendable, Hashable, Codable {
    case scheduled, canceled, running, completed, unknown

    public init(api: String?) {
        switch api?.uppercased() {
        case "SCHEDULED": self = .scheduled
        case "CANCELED": self = .canceled
        case "RUNNING": self = .running
        case "COMPLETED": self = .completed
        default: self = .unknown
        }
    }
}

/// Both feeds name the stop a vehicle heads for as soon as it leaves the last one.
func approachesStop(_ status: String?, percent: Int? = nil) -> Bool {
    ["IN_TRANSIT_TO", "INCOMING_AT"].contains(status?.uppercased()) && (percent ?? 0) < 100
}

public struct TrackedVehicle: Hashable, Sendable, Codable {
    public var vehicleId: String
    public var tripId: String
    public var routeId: String
    public var routeShortName: String = ""
    public var routeType: RouteType = .bus
    public var agencyId: String = ""
    public var routeColor: String = "#009EE3"
    public var routeTextColor: String = "#FFFFFF"
    public var headsign: String = ""
    public var lat: Double
    public var lon: Double
    /// Degrees clockwise from north; 0 also means unknown.
    public var bearing: Double = 0
    public var speed: Double? = nil
    /// Seconds, positive when late.
    public var scheduleDeviation: Int = 0
    public var phase: VehiclePhase = .unknown
    public var status: VehicleStatus = .scheduled
    /// The stop it stands in, or the one it heads for while `approachesStop`.
    public var closestStopId: String? = nil
    public var closestStopName: String? = nil
    /// First stop of the trip, for the "origin → destination" of trains.
    public var originStopName: String? = nil
    public var nextStopId: String? = nil
    public var nextStopTimeOffset: Int? = nil
    public var distanceAlongTrip: Double = 0
    public var totalDistanceAlongTrip: Double = 0
    public var lastUpdate: Date? = nil
    public var licensePlate: String? = nil
    /// FUTÁR's vehicle type, "Volvo 7700A típusú csuklós autóbusz".
    public var model: String? = nil
    public var stale: Bool = false
    public var deviated: Bool = false
    public var stopDistancePercent: Int? = nil
    public var approachesStop: Bool = false

    public var hasValidLocation: Bool { !(lat == 0 && lon == 0) }
    public var isTrain: Bool { isTrainRoute(type: routeType, agencyId: agencyId, shortName: routeShortName) }
    public var delayMinutes: Int { VeszBuszCore.delayMinutes(seconds: scheduleDeviation) }

    private static let clockSkewToleranceSeconds = 60

    /// A phone clock running behind BKK's puts the newest positions slightly in
    /// the future; those count as fresh.
    public func hasFreshPosition(now: Date, maxAgeSeconds: Int) -> Bool {
        guard !stale, let lastUpdate else { return false }
        return (-Self.clockSkewToleranceSeconds...maxAgeSeconds).contains(now.epochSeconds - lastUpdate.epochSeconds)
    }

    public func distance(fromLat lat: Double, lon: Double) -> Double {
        hasValidLocation ? distanceMeters(self.lat, self.lon, lat, lon) : .greatestFiniteMagnitude
    }

    public func hasSimilarBearing(_ other: Double, tolerance: Double = 30) -> Bool {
        let diff = abs(bearing - other)
        return (diff > 180 ? 360 - diff : diff) <= tolerance
    }
}
