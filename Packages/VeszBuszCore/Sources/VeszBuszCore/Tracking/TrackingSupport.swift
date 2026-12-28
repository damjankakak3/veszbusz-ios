import Foundation

/// Time as the trackers see it; tests run it faster.
public struct TrackerClock: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (_ milliseconds: Int) async throws -> Void

    public static let system = TrackerClock(
        now: { Date() },
        sleep: { try await Task.sleep(for: .milliseconds($0)) }
    )

    public var nowMs: Int { now().epochMs }
}

/// The vehicle data a followed ride needs.
public protocol RideSource: Sendable {
    /// `departure` tells which day's run is meant, now when nil.
    func journey(
        tripId: String, vehicleId: String, requireVehicle: Bool, previous: OnboardJourney?, departure: Date?
    ) async throws -> OnboardJourney
    func refresh(_ journey: OnboardJourney) async throws -> OnboardJourney
    func vehicle(tripId: String) async throws -> TrackedVehicle?
    func vehicles(near point: GeoPt, radius: Int) async throws -> [TrackedVehicle]
    func onboard(_ samples: [OnboardPositionSample]) async throws -> [TrackedVehicle]
}

extension VehicleRepository: RideSource {}

extension RideSource {
    /// The journey aboard `vehicle`, nil when it cannot be loaded.
    public func ride(aboard vehicle: TrackedVehicle) async -> OnboardJourney? {
        try? await journey(tripId: vehicle.tripId, vehicleId: vehicle.vehicleId, requireVehicle: true, previous: nil, departure: nil)
    }

    func freshVehicle(tripId: String, now: Date, maxAgeSeconds: Int = BoardingDetector.vehicleMaxAgeSeconds) async -> TrackedVehicle? {
        guard let vehicle = try? await vehicle(tripId: tripId), vehicle.hasValidLocation,
              vehicle.hasFreshPosition(now: now, maxAgeSeconds: maxAgeSeconds) else { return nil }
        return vehicle
    }
}

/// A notification the rider should notice.
public enum TrackingAlert: Hashable, Sendable {
    /// Without `stopsRemaining` only the phone says that the stop is near.
    case approaching(route: String, stopsRemaining: Int?, destination: String)
    /// Right before the stop: the first word may have come minutes ago.
    case getOff(route: String, destination: String)
    /// The vehicle stands there, and nothing was said before.
    case getOffHere(route: String, destination: String)
    case missedStop
    /// Following ended by itself, for this reason.
    case ended(String)
    /// On a vehicle that is not part of the routine: follow that instead?
    case offRoutine(route: String, headsign: String)

    public var title: String {
        switch self {
        case .approaching: "Mindjárt leszállsz"
        case .getOff: "A következőnél szállj le"
        case .getOffHere: "Itt szállsz le"
        case .missedStop: "Talán elmaradt a leszállás"
        case .ended: "Leállt a követés"
        case .offRoutine: "Nem a rutin járata"
        }
    }

    public var body: String {
        switch self {
        case .approaching(let route, let stops, let destination):
            route.isBlank ? Self.approach(destination, stops).prefix(1).uppercased() + Self.approach(destination, stops).dropFirst()
                : "\(route): \(Self.approach(destination, stops))"
        case .getOff(let route, let destination), .getOffHere(let route, let destination): (route.isBlank ? "" : "\(route): ") + destination
        case .missedStop: "A következőnél még leszállhatsz, és visszamehetsz."
        case .ended(let reason): reason
        case .offRoutine(let route, let headsign):
            "\(route.ifBlank("Ez a járat"))\(headsign.isBlank ? "" : " · \(headsign.headsignEnd) felé"). Átváltasz erre?"
        }
    }

    private static func approach(_ destination: String, _ stops: Int?) -> String {
        switch stops {
        case nil: "hamarosan \(destination), készülj a leszálláshoz."
        case 1: "\(destination) a következő megálló."
        case let stops?: "\(stops) megálló múlva \(destination)."
        }
    }
}

/// What the trackers need from the phone.
@MainActor
public protocol TrackingPlatform: AnyObject {
    var isInForeground: Bool { get }
    /// The best position to be had within a few seconds.
    func currentFix() async -> Fix?
    /// Shows the running ride outside the app and keeps location flowing;
    /// nil takes both down.
    func show(_ display: RideDisplay?)
    /// Positions every second or two instead of saving battery.
    func setHighRateLocation(_ enabled: Bool)
    func alert(_ alert: TrackingAlert)
    /// Said by the phone itself at `date`, even if the app is gone by then. A later plan takes its place.
    func planAlert(_ alert: TrackingAlert, at date: Date)
    func dropPlannedAlert()
    func withdrawOffRoutineAlert()
    /// Takes back what was said about a stop on an earlier ride.
    func withdrawStopAlerts()
}

/// The running ride in short: Live Activity, Dynamic Island and mini player.
public struct RideDisplay: Hashable, Sendable, Codable {
    public struct Badge: Hashable, Sendable, Codable {
        public var name: String
        public var color: String
        public var textColor: String

        public init(_ name: String, color api: String?) {
            self.name = name
            color = RouteColors.hex(name, api: api)
            textColor = RouteColors.readableText(on: color)
        }
    }

    public struct Departure: Hashable, Sendable, Codable {
        public var badge: Badge
        public var time: Date
        public var live: Bool
        /// Its time has passed, and nobody knows whether it has left.
        public var isLate = false
    }

    /// "Felszálltam" for a departure nobody has live data on.
    public struct BoardingOffer: Hashable, Sendable, Codable {
        public var route: String
        public var tripId: String
    }

    public var title: String
    public var detail: String = ""
    /// Riding when set.
    public var badge: Badge? = nil
    public var nextStop: String? = nil
    public var arrival: Date? = nil
    public var stopsRemaining: Int? = nil
    /// Stops from boarding to the destination.
    public var stopsTotal: Int? = nil
    /// The position is old or missing.
    public var stale: Bool = false
    public var scheduleOnly: Bool = false
    public var departures: [Departure] = []
    public var boarding: BoardingOffer? = nil
    /// Riding as part of a routine, so "Nem szálltam fel" makes sense.
    public var canUndoBoarding = false
    public var isShared = false
    /// Stopping it ends the whole routine.
    public var isRoutine = false
    /// Arrived: nobody has to be told when following stops now.
    public var isOver = false

    public var progress: Double? {
        guard let stopsRemaining, let stopsTotal, stopsTotal > 0 else { return nil }
        return (Double(stopsTotal - stopsRemaining) / Double(stopsTotal)).clamped(to: 0...1)
    }

    public init(title: String, detail: String = "", departures: [Departure] = [], boarding: BoardingOffer? = nil) {
        self.title = title
        self.detail = detail
        self.departures = departures
        self.boarding = boarding
    }

    /// Nil once the vehicle is at the end of the ride.
    public init?(_ journey: OnboardJourney, boardIndex: Int, stale: Bool) {
        let index = journey.goalIndex
        guard let destination = journey.stops[safe: index], index > journey.currentStopIndex else { return nil }
        title = destination.stop.name
        badge = Badge(journey.route.shortName.ifBlank(journey.vehicle.routeShortName.ifBlank("Járat")), color: journey.route.color)
        nextStop = journey.nextStop?.stop.name
        arrival = destination.effectiveArrival
        stopsRemaining = index - journey.currentStopIndex
        stopsTotal = index - boardIndex.clamped(to: 0...index - 1)
        self.stale = stale || journey.vehicle.stale
        scheduleOnly = journey.scheduleOnly
    }
}

/// Ids like "ghost_…" stand for a trip without a known vehicle.
public func isStableVehicleId(_ id: String?) -> Bool { !(id ?? "").isBlank && id?.hasPrefix("ghost_") == false }

/// The first car of a coupled set: "V1230-V1231-V1232" becomes "V1230".
public func leadVehicleUnit(_ value: String) -> String {
    let parts = value.split(separator: "-", omittingEmptySubsequences: false)
    return parts.count >= 3 ? String(parts[0]) : value
}

public func storedVehicleId(_ id: String?) -> String? { id.flatMap { isStableVehicleId($0) ? leadVehicleUnit($0) : nil } }

/// Meters travelled between two stops: along the line's shape when it is
/// known and both stops lie on it, else stop to stop.
public func riddenMeters(_ stops: [JourneyStop], from: Int, to: Int, shape: String?) -> Int? {
    guard !stops.isEmpty else { return nil }
    let from = from.clamped(to: 0...stops.lastIndex), to = to.clamped(to: 0...stops.lastIndex)
    guard to > from else { return nil }
    func length(_ points: some Collection<GeoPt>) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + distanceMeters($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
    }
    func point(_ index: Int) -> GeoPt { GeoPt(lat: stops[index].stop.lat, lon: stops[index].stop.lon) }
    let line = Polyline.decode(shape)
    func nearest(_ stop: GeoPt) -> Int? {
        guard isValidCoordinate(stop.lat, stop.lon) else { return nil }
        return line.indices.map { ($0, distanceMeters(stop.lat, stop.lon, line[$0].lat, line[$0].lon)) }
            .firstMin { $0.1 }.flatMap { $0.1 <= 150 ? $0.0 : nil }
    }
    if let start = nearest(point(from)), let end = nearest(point(to)), end > start {
        return length(line[start...end]).roundedInt
    }
    return length((from...to).map(point)).roundedInt
}
