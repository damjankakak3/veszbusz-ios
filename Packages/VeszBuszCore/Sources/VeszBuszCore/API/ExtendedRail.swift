import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Decodes to nil instead of failing the whole answer.
struct Lenient<Value: Decodable & Sendable>: Decodable, Sendable {
    var value: Value?

    init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(Value.self) }
}

/// A list that loses only what cannot be read, not everything over one bad row.
struct LenientList<Value: Decodable & Sendable>: Decodable, Sendable {
    var values: [Value]
    /// Nothing was lost.
    var isWhole: Bool

    init(from decoder: any Decoder) throws {
        let rows = try decoder.singleValueContainer().decode([Lenient<Value>].self)
        values = rows.compactMap(\.value)
        isWhole = values.count == rows.count
    }
}

// The extended rail source's answers (GraphQL). Everything optional.

struct RailStop: Codable, Sendable {
    var gtfsId: String?
    var name: String?
    var lat: Double?
    var lon: Double?
    var platformCode: String?
}

struct RailRoute: Codable, Sendable {
    var longName: String?
    var color: String?
    var textColor: String?
}

struct RailService: Codable, Sendable {
    var name: String?
    var fromStopIndex: Int?
    var tillStopIndex: Int?
}

struct RailVehicle: Codable, Sendable {
    struct Relationship: Codable, Sendable {
        var status: String?
        var stop: RailStop?
    }

    struct Trip: Codable, Sendable {
        var gtfsId: String?
        var tripShortName: String?
        var tripHeadsign: String?
        /// "2026-10-05"
        var serviceDate: String?
        var route: RailRoute?
        var infoServices: [RailService]?
    }

    var vehicleId: String?
    var lat: Double?
    var lon: Double?
    var heading: Double?
    var speed: Double?
    var lastUpdated: Int?
    var vehicleModel: String?
    var uicCode: String?
    var stopRelationship: Relationship?
    var nextStop: Relationship?
    var trip: Trip?

    var approachesStop: Bool { VeszBuszCore.approachesStop(stopRelationship?.status) }
}

struct RailTrip: Codable, Sendable {
    /// Times are seconds after `serviceDay`, the day's local midnight.
    struct Call: Codable, Sendable {
        var stop: RailStop?
        var scheduledArrival: Int?
        var realtimeArrival: Int?
        var scheduledDeparture: Int?
        var realtimeDeparture: Int?
        var realtime: Bool?
        var serviceDay: Int?
    }

    struct Alert: Codable, Sendable {
        var alertHeaderText: String?
        var alertDescriptionText: String?
    }

    struct Geometry: Codable, Sendable { var points: String? }

    var gtfsId: String?
    var tripShortName: String?
    var tripHeadsign: String?
    var route: RailRoute?
    var stoptimesForDate: [Call]?
    var infoServices: [RailService]?
    var serviceDescriptions: [String]?
    var alerts: [Alert]?
    var vehiclePositions: [RailVehicle]?
    var tripGeometry: Geometry?
}

struct RailRouteTrips: Codable, Sendable {
    struct Trip: Codable, Sendable { var gtfsId: String? }

    var shortName: String?
    var mode: String?
    var trips: [Trip]?
}

private struct RailEnvelope<Field: Decodable & Sendable>: Decodable { var data: [String: Lenient<Field>]? }

/// Client of the extended rail source. The backend hands out its address, and
/// without one every feature built on it is simply off. Two requests at a time,
/// a minute's rest after a limit, and every failure is a nil.
actor ExtendedRailClient {
    static let servicesFields =
        "infoServices(language: \"hu\", onlyDisplayable: true) { name fromStopIndex tillStopIndex }"
    private static let limitPauseMs = 60_000

    private let transport: any HTTPTransport
    private(set) var url: URL?
    private var pausedUntilMs = 0
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(transport: any HTTPTransport, url: String? = nil) {
        self.transport = transport
        self.url = url.flatMap(Self.usable)
    }

    var isEnabled: Bool { url != nil }

    /// A missing or blank address turns the source off.
    func update(_ raw: String?) { url = raw.flatMap(Self.usable) }

    static func usable(_ raw: String) -> URL? {
        let text = raw.trimmed
        return text.hasPrefix("https://") && text.count <= 300 ? URL(string: text) : nil
    }

    static func quote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The answer's fields by alias; nil when off or on any failure.
    func query<T: Decodable & Sendable>(_ query: String, as type: T.Type) async -> [String: T]? { try? await ask(query, as: type) }

    /// Throws where the network or the server is to blame, which says nothing about the train.
    func ask<T: Decodable & Sendable>(_ query: String, as type: T.Type) async throws -> [String: T]? {
        guard let url else { return nil }
        guard Date().epochMs >= pausedUntilMs else { throw APIError.http(429) }
        await acquire()
        defer { release() }
        // Those before this one may have been told to stop.
        guard Date().epochMs >= pausedUntilMs else { throw APIError.http(429) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["query": query])
        let result = try await transport.send(request)
        if result.status == 403 || result.status == 429 { pausedUntilMs = Date().epochMs + Self.limitPauseMs }
        guard result.isSuccess else { throw APIError.http(result.status) }
        return (try? JSONDecoder().decode(RailEnvelope<T>.self, from: result.data))?.data?.compactMapValues(\.value)
    }

    func list<T: Decodable & Sendable>(_ query: String, field: String, of type: T.Type) async -> [T]? {
        await self.query(query, as: [Lenient<T>].self)?[field]?.compactMap(\.value)
    }

    private func acquire() async {
        if running < 2 { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}
