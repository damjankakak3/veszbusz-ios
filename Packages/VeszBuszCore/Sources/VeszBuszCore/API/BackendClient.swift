import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Hands out the signed-in user's ID token.
public protocol TokenProvider: Sendable {
    /// Nil when nobody is signed in.
    func idToken(forceRefresh: Bool) async throws -> String?
}

public struct RemoteConfig: Decodable, Sendable {
    /// Address of the extended rail source; empty switches it off.
    public var api2: String?
}

public struct BackendStop: Decodable, Sendable {
    public var id: String
    public var name: String
    public var code: String?
    public var lat: Double
    public var lon: Double
    public var direction: String?
    public var wheelchairAccessible: Bool?
    public var routeIds: [String]?
    public var routeShortNames: [String]?
    public var routeColors: [String]?
    public var locationType: Int?

    public var domain: TransitStop {
        TransitStop(
            id: id, name: name, code: code, lat: lat, lon: lon, direction: sanitizeStopDirection(direction),
            wheelchairAccessible: wheelchairAccessible ?? false, routeIds: routeIds ?? [],
            routeShortNames: routeShortNames ?? [], routeColors: routeColors ?? [], locationType: locationType ?? 0
        )
    }
}

public struct BugReport: Encodable, Sendable {
    public var category: String
    public var whatTried: String
    public var whatWrong: String
    public var deviceInfo: String?
    public var logs: String?
    public var appVersion: String

    public init(
        category: String,
        whatTried: String,
        whatWrong: String,
        deviceInfo: String? = nil,
        logs: String? = nil,
        appVersion: String
    ) {
        self.category = category
        self.whatTried = whatTried
        self.whatWrong = whatWrong
        self.deviceInfo = deviceInfo
        self.logs = logs
        self.appVersion = appVersion
    }
}

/// Our own backend.
public struct BackendClient: Sendable {
    public let config: CoreConfig
    public let transport: any HTTPTransport
    public let tokens: any TokenProvider

    public init(config: CoreConfig, transport: any HTTPTransport, tokens: any TokenProvider) {
        self.config = config
        self.transport = transport
        self.tokens = tokens
    }

    public func send(
        _ path: String, method: String = "GET", query: [(String, String)] = [], body: (any Encodable & Sendable)? = nil,
        headers: [String: String] = [:], authenticated: Bool = false, timeout: TimeInterval? = nil
    ) async throws -> HTTPResult {
        var parts = URLComponents(string: config.backendBaseURL + path)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = parts?.url else { throw APIError.rejected("Hibás kérés.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        guard authenticated else { return try await transport.send(request) }
        for forceRefresh in [false, true] {
            guard let token = try await tokens.idToken(forceRefresh: forceRefresh) else { throw APIError.notSignedIn }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let result = try await transport.send(request)
            // A stale token gets one more try with a new one.
            if result.status != 401 || forceRefresh { return result }
        }
        throw APIError.http(401)
    }

    public func load<T: Decodable>(
        _ path: String, method: String = "GET", query: [(String, String)] = [], body: (any Encodable & Sendable)? = nil,
        headers: [String: String] = [:], authenticated: Bool = false
    ) async throws -> T {
        let result = try await send(path, method: method, query: query, body: body, headers: headers, authenticated: authenticated)
        guard result.isSuccess else { throw APIError.http(result.status) }
        return try JSONDecoder().decode(T.self, from: result.data)
    }

    public func remoteConfig(instanceId: String, signedIn: Bool) async throws -> RemoteConfig {
        try await load("config", headers: [
            "X-Instance-ID": instanceId, "X-App-Version": config.appVersion,
            "X-Auth-State": signedIn ? "signed_in" : "anonymous", "X-Client-Key": config.clientKey,
        ])
    }

    public func stops() async throws -> [TransitStop] {
        let stops: LenientList<BackendStop> = try await load("stops")
        return stops.values.map(\.domain)
    }

    /// Nil when the collector has nothing on this stop yet.
    public func delayStats(stopId: String) async throws -> DelayStats? {
        let id = stopId.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) ?? stopId
        let result = try await send("delays/stop/\(id)")
        guard result.isSuccess else { throw APIError.http(result.status) }
        return result.status == 204 ? nil : try JSONDecoder().decode(DelayStats.self, from: result.data)
    }

    public func report(_ report: BugReport) async throws {
        let result = try await send("user/bug-report", method: "POST", body: report, authenticated: true)
        guard result.isSuccess else { throw APIError.http(result.status) }
    }

    public func deleteAccount() async throws {
        let result = try await send("user/account", method: "DELETE", authenticated: true)
        guard result.isSuccess else { throw APIError.http(result.status) }
    }
}

// MARK: Journey planner

extension BackendClient {
    private struct PlanResponse: Decodable {
        struct Point: Decodable { var stopId: String?; var name: String?; var stopName: String?; var lat: Double?; var lon: Double? }
        struct Geometry: Decodable { var points: String? }

        struct Leg: Decodable {
            var mode: String
            var isTransit: Bool
            var routeId: String?
            var tripId: String?
            var routeShortName: String?
            var routeColor: String?
            var routeTextColor: String?
            var routeDescription: String?
            var headsign: String?
            var from: Point
            var to: Point
            var departure: Int
            var arrival: Int
            var durationSeconds: Int
            var stopCount: Int?
            var intermediateStops: [Point]?
            var legGeometry: Geometry?
            var alertIds: [String]?
            var distanceMeters: Int?
        }

        struct Itinerary: Decodable {
            var id: String
            var durationSeconds: Int
            var transitSeconds: Int?
            var walkSeconds: Int?
            var waitSeconds: Int?
            var walkMeters: Int?
            var transfers: Int
            var startTime: Int
            var endTime: Int
            var summary: String?
            var alertCount: Int?
            var alertSummaries: [String]?
            var legs: [Leg]?
        }

        var origin: Point
        var destination: Point
        var generatedAt: Int
        var itineraries: [Itinerary]?
    }

    public func plan(from point: GeoPt, to stopId: String) async throws -> RoutePlan {
        let result = try await send("route", query: [("lat", "\(point.lat)"), ("lon", "\(point.lon)"), ("to", stopId)])
        guard result.isSuccess else {
            struct Failure: Decodable { var code: String? }
            let code = (try? JSONDecoder().decode(Failure.self, from: result.data))?.code
            throw APIError.rejected(Self.planError(code, status: result.status))
        }
        let plan = try JSONDecoder().decode(PlanResponse.self, from: result.data)
        func stop(_ point: PlanResponse.Point) -> PlannedStopPoint {
            PlannedStopPoint(stopId: point.stopId ?? "", name: point.name ?? "", lat: point.lat ?? 0, lon: point.lon ?? 0)
        }
        return RoutePlan(
            origin: GeoPt(lat: plan.origin.lat ?? point.lat, lon: plan.origin.lon ?? point.lon),
            destination: RouteDestination(
                stopId: plan.destination.stopId ?? stopId, stopName: plan.destination.stopName ?? "",
                lat: plan.destination.lat, lon: plan.destination.lon
            ),
            generatedAt: Date(epochMs: plan.generatedAt),
            itineraries: (plan.itineraries ?? []).map { itinerary in
                PlannedItinerary(
                    id: itinerary.id, durationSeconds: itinerary.durationSeconds, transitSeconds: itinerary.transitSeconds ?? 0,
                    walkSeconds: itinerary.walkSeconds ?? 0, waitSeconds: itinerary.waitSeconds ?? 0,
                    walkMeters: itinerary.walkMeters ?? 0, transfers: itinerary.transfers,
                    startTime: Date(epochMs: itinerary.startTime), endTime: Date(epochMs: itinerary.endTime),
                    summary: itinerary.summary ?? "", alertCount: itinerary.alertCount ?? 0,
                    alertSummaries: itinerary.alertSummaries ?? [],
                    legs: (itinerary.legs ?? []).map { leg in
                        PlannedLeg(
                            mode: leg.mode, isTransit: leg.isTransit, routeId: leg.routeId, tripId: leg.tripId,
                            routeShortName: leg.routeShortName, routeColor: leg.routeColor, routeTextColor: leg.routeTextColor,
                            routeDescription: leg.routeDescription, headsign: leg.headsign, from: stop(leg.from), to: stop(leg.to),
                            departure: Date(epochMs: leg.departure), arrival: Date(epochMs: leg.arrival),
                            durationSeconds: leg.durationSeconds, stopCount: leg.stopCount ?? 0,
                            intermediateStops: (leg.intermediateStops ?? []).map(stop), geometryPoints: leg.legGeometry?.points,
                            alertIds: leg.alertIds ?? [], distanceMeters: leg.distanceMeters
                        )
                    }
                ).withoutPassedLifts
            }
        )
    }

    private static func planError(_ code: String?, status: Int) -> String {
        switch code {
        case "INVALID_COORDINATES": "Érvénytelen kiindulópont."
        case "INVALID_DESTINATION": "Érvénytelen célmegálló."
        case "DESTINATION_NOT_FOUND": "A célmegálló nem található."
        case "UPSTREAM_TIMEOUT": "A BKK szervere nem válaszol, próbáld újra."
        case "UPSTREAM_ERROR": "Nem sikerült útvonalat tervezni, próbáld újra később."
        case "RATE_LIMITED": "Túl sok kérés, várj egy percet."
        default: status >= 500 ? "Szerverhiba (\(status)), próbáld újra később." : "Érvénytelen kérés (\(status))."
        }
    }
}

// MARK: Timetables outside Budapest

extension BackendClient {
    public func searchRegionalStops(_ query: String) async throws -> [TransitV2Stop] {
        struct Stop: Decodable {
            struct Source: Decodable { var operator_name: String?; var route_short_names: [String]? }
            var global_stop_id: String
            var display_name: String
            var city: String?
            var lat: Double?
            var lon: Double?
            var sources: [Source]?
        }
        let stops: [Stop] = try await load("transit/search", query: [("q", query)])
        return stops.map { stop in
            let sources = stop.sources ?? []
            return TransitV2Stop(
                globalStopId: stop.global_stop_id, name: stop.display_name, city: stop.city ?? "",
                lat: stop.lat ?? 0, lon: stop.lon ?? 0,
                routeShortNames: sources.flatMap { $0.route_short_names ?? [] }.distinct { $0 },
                operatorName: sources.lazy.compactMap { $0.operator_name?.nonBlank }.first ?? "Volánbusz"
            )
        }
    }

    public func regionalArrivals(_ stopId: String) async throws -> TransitV2Arrivals {
        struct Response: Decodable {
            struct Arrival: Decodable {
                var route_short_name: String?
                var headsign: String?
                var scheduled_time: String?
                var predicted_time: String?
                var realtime: Bool?
                var trip_id: String?
                var departure_seconds: Int?
            }
            var stop_name: String?
            var data_type: String?
            var source_label: String?
            var arrivals: [Arrival]?
            var warnings: [String]?
        }
        let response: Response = try await load("transit/arrivals", query: [("globalStopId", stopId)])
        let type: TransitV2DataType = switch response.data_type {
        case "realtime": .realtime
        case "scheduled": .scheduled
        default: .unsupported
        }
        return TransitV2Arrivals(
            stopName: response.stop_name ?? "", dataType: type, sourceLabel: response.source_label ?? "",
            warning: response.warnings?.first,
            departures: (response.arrivals ?? []).map {
                TransitV2Departure(
                    routeShortName: $0.route_short_name ?? "", headsign: $0.headsign ?? "",
                    departureEpochMs: Date(iso: $0.predicted_time ?? $0.scheduled_time)?.epochMs,
                    isRealtime: $0.realtime ?? false, tripId: $0.trip_id ?? "", departureSeconds: $0.departure_seconds
                )
            }
        )
    }

    public func regionalTrip(_ tripId: String) async throws -> [TransitV2TripStop] {
        struct Trip: Decodable {
            struct Stop: Decodable {
                var seq: Int?
                var stop_id: String?
                var name: String?
                var lat: Double?
                var lon: Double?
                var departure_seconds: Int?
            }
            var stops: [Stop]?
        }
        let trip: Trip = try await load("transit/trip", query: [("tripId", tripId)])
        return (trip.stops ?? []).map {
            TransitV2TripStop(
                seq: $0.seq ?? 0, stopId: $0.stop_id ?? "", name: $0.name ?? "", lat: $0.lat ?? 0, lon: $0.lon ?? 0,
                departureSeconds: $0.departure_seconds ?? 0
            )
        }
    }
}
