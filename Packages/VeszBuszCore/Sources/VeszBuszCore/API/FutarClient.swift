import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// BKK FUTÁR's public transit API.
struct FutarClient: Sendable {
    let config: CoreConfig
    let transport: any HTTPTransport

    init(config: CoreConfig, transport: any HTTPTransport) {
        self.config = config
        self.transport = transport
    }

    private func request(_ path: String, _ query: [(String, String?)]) throws -> URLRequest {
        var parts = URLComponents(string: config.bkkBaseURL + path)
        parts?.queryItems = (query + [("key", config.bkkKey), ("version", "4")])
            .compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        guard let url = parts?.url else { throw APIError.rejected("Hibás kérés.") }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("hu-HU", forHTTPHeaderField: "Accept-Language")
        request.setValue("ios", forHTTPHeaderField: "X-Client-Platform")
        request.setValue(config.appVersion, forHTTPHeaderField: "X-Client-Version")
        request.setValue("VezBusz/\(config.appVersion) (iOS)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func load<T: Decodable>(_ request: URLRequest) async throws -> T {
        let result = try await transport.send(request)
        guard result.isSuccess else { throw APIError.http(result.status) }
        return try JSONDecoder().decode(T.self, from: result.data)
    }

    /// `type` is "ROUTE", "STOP" or nil for stops by name.
    func search(_ query: String, type: String? = nil) async throws -> FutarResponse<FutarSearchEntry> {
        try await load(request("search.json", [("query", query), ("type", type)]))
    }

    func stops(near point: GeoPt, radius: Int) async throws -> FutarListResponse<FutarStop> {
        try await load(request("stops-for-location.json", location(point, radius)))
    }

    /// FUTÁR answers with an error when asked for more.
    static let mostDepartures = 200

    func arrivals(
        stopId: String, minutesBefore: Int = 0, minutesAfter: Int
    ) async throws -> FutarResponse<FutarArrivalsEntry> {
        try await load(request("arrivals-and-departures-for-stop.json", [
            ("stopId", stopId), ("minutesBefore", "\(minutesBefore)"), ("minutesAfter", "\(minutesAfter)"),
            // By itself it stops at 60, which is twenty minutes at Deák Ferenc tér.
            ("limit", "\(Self.mostDepartures)"),
        ]))
    }

    /// The next departures of several stops together, only what the answer itself carries.
    func departures(stopIds: [String], minutesAfter: Int) async throws -> FutarResponse<FutarArrivalsEntry> {
        try await load(request("arrivals-and-departures-for-stop.json", stopIds.map { ("stopId", $0) } + [
            ("minutesBefore", "0"), ("minutesAfter", "\(minutesAfter)"), ("onlyDepartures", "true"),
            ("includeReferences", "false"),
            ("limit", "\(Self.mostDepartures)"),
        ]))
    }

    /// Everything that leaves from a stop today.
    func schedule(stopId: String) async throws -> FutarResponse<FutarScheduleEntry> {
        try await load(request("schedule-for-stop.json", [("stopId", stopId), ("onlyDepartures", "true")]))
    }

    func vehicles(near point: GeoPt, radius: Int) async throws -> FutarListResponse<FutarVehicle> {
        try await load(request("vehicles-for-location.json", location(point, radius)))
    }

    /// Vehicles heading to a stop, each with its trip and model.
    func vehicles(stopId: String) async throws -> FutarListResponse<FutarVehicle> {
        try await load(request("vehicles-for-stop.json", [("stopId", stopId)]))
    }

    /// FUTÁR refuses somewhere above 25 routes, so callers send them in chunks.
    func vehicles(routeIds: [String]) async throws -> FutarListResponse<FutarVehicle> {
        try await load(request("vehicles-for-route.json", routeIds.map { ("routeId", $0) }))
    }

    func trip(_ tripId: String, date: String, references: Bool = true) async throws -> FutarResponse<FutarTripEntry> {
        try await load(request("trip-details.json", [
            ("tripId", tripId), ("date", date), ("includeReferences", references ? "true" : "false"),
        ]))
    }

    func route(_ routeId: String) async throws -> FutarResponse<FutarRouteEntry> {
        try await load(request("route-details.json", [("routeId", routeId), ("related", "false")]))
    }

    /// Matches a rolling phone trace to vehicles.
    func onboard(_ samples: [OnboardPositionSample]) async throws -> FutarListResponse<FutarVehicle> {
        struct Position: Encodable {
            let lat: Double, lon: Double, timestamp: Int, accuracy: Double?, speed: Double?
        }
        var request = try request("onboard-depart-search.json", [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(samples.map {
            Position(
                lat: $0.lat, lon: $0.lon, timestamp: $0.timestamp,
                accuracy: $0.accuracyMeters, speed: $0.speedMetersPerSecond
            )
        })
        return try await load(request)
    }

    private func location(_ point: GeoPt, _ radius: Int) -> [(String, String?)] {
        [("lat", "\(point.lat)"), ("lon", "\(point.lon)"), ("radius", "\(radius)")]
    }
}
