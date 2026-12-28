import Foundation

// BKK FUTÁR's JSON (OneBusAway style, version 4). Everything is optional: the
// feed leaves fields out freely.

struct FutarResponse<Entry: Decodable & Sendable>: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        var entry: Entry?
        var references: FutarReferences?
    }

    var status: String?
    var code: Int?
    var text: String?
    var data: Payload?

    var isSuccess: Bool { futarSuccess(code: code, text: text, status: status) }
}

/// Endpoints that answer with `data.list` instead of `data.entry`.
struct FutarListResponse<Element: Decodable & Sendable>: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        var list: [Element]?
        var references: FutarReferences?
    }

    var status: String?
    var code: Int?
    var text: String?
    var data: Payload?

    var isSuccess: Bool { futarSuccess(code: code, text: text, status: status) }
}

private func futarSuccess(code: Int?, text: String?, status: String?) -> Bool {
    (200...299).contains(code ?? 0)
        && (text?.uppercased() == "OK" || status?.uppercased() == "OK" || status == "true")
}

struct FutarReferences: Decodable, Sendable {
    var routes: [String: FutarRoute]?
    var stops: [String: FutarStop]?
    var trips: [String: FutarTrip]?
    var situations: [String: FutarAlert]?
    var alerts: [String: FutarAlert]?

    func route(_ id: String?) -> FutarRoute? { id.flatMap { routes?[$0] } }
    func stop(_ id: String?) -> FutarStop? { id.flatMap { stops?[$0] } }
    func trip(_ id: String?) -> FutarTrip? { id.flatMap { trips?[$0] } }
    func alert(_ id: String) -> FutarAlert? { situations?[id] ?? alerts?[id] }
    /// The newest first. A dictionary's own order changes from one answer to the next.
    var allAlerts: [FutarAlert] {
        [situations, alerts].compactMap { $0?.values }.flatMap { $0 }.sorted { ($0.start ?? 0, $0.id ?? "") > ($1.start ?? 0, $1.id ?? "") }
    }
}

struct FutarStop: Decodable, Sendable {
    var id: String?
    var code: String?
    var name: String?
    var lat: Double?
    var lon: Double?
    var direction: String?
    var locationType: Int?
    var wheelchairBoarding: Bool?
    var routeIds: [String]?
    var staticRouteIds: [String]?
    /// "BUS", "TRAM", "RAIL"…
    var type: String?

    var domain: TransitStop {
        TransitStop(
            id: id ?? "", name: name ?? "", code: code, lat: lat ?? 0, lon: lon ?? 0, direction: direction,
            wheelchairAccessible: wheelchairBoarding == true, routeIds: routeIds ?? staticRouteIds ?? [],
            locationType: locationType ?? 0
        )
    }
}

struct FutarRoute: Decodable, Sendable {
    var id: String?
    var shortName: String?
    var nullSafeShortName: String?
    var longName: String?
    var description: String?
    var type: String?
    var color: String?
    var textColor: String?
    var agencyId: String?
    var iconDisplayText: String?

    var displayName: String { shortName ?? nullSafeShortName ?? iconDisplayText ?? id ?? "" }
    var hexColor: String { color.map { $0.hasPrefix("#") ? $0 : "#\($0)" } ?? RouteColors.fallback }
    var hexTextColor: String { textColor.map { $0.hasPrefix("#") ? $0 : "#\($0)" } ?? "#FFFFFF" }
    var routeType: RouteType { RouteType(api: type) }
    /// "BKK_MP52" is the bus that stands in for the metro M2 and carries its name.
    var isReplacement: Bool { id?.wholeMatch(of: /BKK_[A-Z]P\d+/) != nil }

    /// The name without a feed prefix ("volan_1026"); nil when nothing is left.
    var riderName: String? {
        guard var name = (shortName ?? nullSafeShortName ?? iconDisplayText)?.trimmed else { return nil }
        let prefixes = ["BKK_", "volan_", "volan", "BP_", "MAV_", "MÁV_", "GTFS_"]
        if let prefix = prefixes.first(where: { name.lowercased().hasPrefix($0.lowercased()) }) {
            name = String(name.dropFirst(prefix.count))
        }
        return name.nonBlank
    }

    var domain: TransitRoute {
        TransitRoute(
            id: id ?? "", shortName: displayName, longName: (longName ?? "").restoringPlus, description: (description ?? "").restoringPlus,
            color: hexColor, textColor: hexTextColor, type: routeType, agencyId: agencyId ?? ""
        )
    }
}

struct FutarTrip: Decodable, Sendable {
    var id: String?
    var routeId: String?
    var routeShortName: String?
    var tripHeadsign: String?
    var bikesAllowed: Bool?
    var directionId: String?
}

struct FutarPosition: Codable, Sendable {
    var lat: Double?
    var lon: Double?
}

struct FutarTripStatus: Decodable, Sendable {
    var activeTripId: String?
    var vehicleId: String?
    var totalDistanceAlongTrip: Double?
    var distanceAlongTrip: Double?
    var position: FutarPosition?
    var orientation: Double?
    var closestStop: String?
    var nextStop: String?
    var nextStopTimeOffset: Int?
    var phase: String?
    var status: String?
    var scheduleDeviation: Int?
    var lastKnownLocation: FutarPosition?
    var lastKnownOrientation: Double?
}

struct FutarVehicle: Decodable, Sendable {
    var vehicleId: String?
    var tripId: String?
    var routeId: String?
    var tripStatus: FutarTripStatus?
    var lastUpdateTime: Int?
    var lastLocationUpdateTime: Int?
    var stopId: String?
    var stopSequence: Int?
    var bearing: Double?
    var location: FutarPosition?
    /// The destination.
    var label: String?
    var licensePlate: String?
    /// The vehicle type.
    var model: String?
    var status: String?
    var serviceDate: String?
    var stale: Bool?
    var deviated: Bool?
    var stopDistancePercent: Int?

    var approachesStop: Bool { VeszBuszCore.approachesStop(status, percent: stopDistancePercent) }

    func domain(_ references: FutarReferences?, routeId fixedRoute: String? = nil) -> TrackedVehicle {
        let trip = references?.trip(tripId)
        let route = references?.route(fixedRoute ?? routeId)
        let position = location ?? tripStatus?.position ?? tripStatus?.lastKnownLocation
        return TrackedVehicle(
            vehicleId: vehicleId ?? "",
            tripId: tripId ?? tripStatus?.activeTripId ?? "",
            routeId: routeId ?? trip?.routeId ?? "",
            routeShortName: trip?.routeShortName ?? route?.displayName ?? "",
            routeType: RouteType(api: route?.type),
            agencyId: route?.agencyId ?? "",
            routeColor: route?.hexColor ?? RouteColors.fallback,
            routeTextColor: route?.hexTextColor ?? "#FFFFFF",
            headsign: (label ?? trip?.tripHeadsign ?? "").withoutCoolMark,
            lat: position?.lat ?? 0,
            lon: position?.lon ?? 0,
            bearing: bearing ?? tripStatus?.orientation ?? tripStatus?.lastKnownOrientation ?? 0,
            scheduleDeviation: tripStatus?.scheduleDeviation ?? 0,
            phase: VehiclePhase(api: tripStatus?.phase),
            status: VehicleStatus(api: status ?? tripStatus?.status),
            closestStopId: stopId ?? tripStatus?.closestStop,
            closestStopName: references?.stop(stopId)?.name,
            nextStopId: tripStatus?.nextStop,
            nextStopTimeOffset: tripStatus?.nextStopTimeOffset,
            distanceAlongTrip: tripStatus?.distanceAlongTrip ?? 0,
            totalDistanceAlongTrip: tripStatus?.totalDistanceAlongTrip ?? 0,
            lastUpdate: futarDate(lastLocationUpdateTime) ?? futarDate(lastUpdateTime),
            licensePlate: licensePlate,
            model: model,
            stale: stale ?? false,
            deviated: deviated ?? false,
            stopDistancePercent: stopDistancePercent,
            approachesStop: approachesStop
        )
    }
}

/// FUTÁR mixes epoch seconds and milliseconds; 0 means missing.
func futarDate(_ value: Int?) -> Date? {
    guard let value, value > 0 else { return nil }
    return value >= 100_000_000_000 ? Date(epochMs: value) : Date(epoch: value)
}

struct FutarStopTime: Decodable, Sendable {
    var stopId: String?
    var tripId: String?
    var stopHeadsign: String?
    var arrivalTime: Int?
    var departureTime: Int?
    var predictedArrivalTime: Int?
    var predictedDepartureTime: Int?
    var stopSequence: Int?
    var serviceDate: String?
    var wheelchairAccessible: Bool?
    var canceled: Bool?
    var alertIds: [String]?
    var requiresFirstDoorBoarding: Bool?
    var mayRequireBooking: Bool?
    var pickupAllowed: Bool?
    var dropOffAllowed: Bool?

    /// When it leaves, planned and predicted. Many stand for minutes at a stop, so the two have to be of the same event.
    var leaving: (planned: Date, predicted: Date?)? {
        guard let planned = scheduledDepartureDate else { return nil }
        if let predicted = futarDate(predictedDepartureTime) { return (planned, predicted) }
        guard let arrives = futarDate(predictedArrivalTime) else { return (planned, nil) }
        // One that stands here waits for its time, one that does not leaves as it comes.
        return (planned, scheduledArrivalDate == planned ? arrives : max(planned, arrives))
    }

    var scheduledArrivalDate: Date? { futarDate(arrivalTime) ?? futarDate(departureTime) }
    var scheduledDepartureDate: Date? { futarDate(departureTime) ?? futarDate(arrivalTime) }

    /// Bound for the very place it is at. The first stop of a round trip is bound for itself too: that one is number 1, and nothing arrives there.
    func ends(at name: String?) -> Bool { (stopSequence ?? 0) > 1 && arrivalTime != nil && name != nil && stopHeadsign?.headsignEnd == name }
}

struct FutarArrivalsEntry: Decodable, Sendable {
    var stopTimes: [FutarStopTime]?
}

/// A stop's whole day, line by line. Only what tells the lines and their directions.
struct FutarScheduleEntry: Decodable, Sendable {
    struct Line: Decodable, Sendable {
        var routeId: String?
        var directions: [Direction]?
    }
    struct Direction: Decodable, Sendable {
        struct Call: Decodable, Sendable {
            var stopHeadsign: String?
            var arrivalTime: Int?
        }
        var directionId: String?
        var stopTimes: [Call]?
    }
    var schedules: [Line]?
}

struct FutarTripEntry: Decodable, Sendable {
    struct Vehicle: Decodable, Sendable {
        var vehicleId: String?
        var stopId: String?
        var stopSequence: Int?
        var routeId: String?
        var bearing: Double?
        var location: FutarPosition?
        var licensePlate: String?
        var label: String?
        var model: String?
        var lastUpdateTime: Int?
        var stale: Bool?
        var deviated: Bool?
        var status: String?
        var stopDistancePercent: Int?

        var approachesStop: Bool { VeszBuszCore.approachesStop(status, percent: stopDistancePercent) }
    }

    struct Shape: Decodable, Sendable { var points: String? }
    struct Schedule: Decodable, Sendable { var stopTimes: [FutarStopTime]? }

    var tripId: String?
    var serviceDate: String?
    var vehicle: Vehicle?
    var stopTimes: [FutarStopTime]?
    var polyline: Shape?
    var alertIds: [String]?
    var mayRequireBooking: Bool?
    var status: FutarTripStatus?
    var schedule: Schedule?

    var calls: [FutarStopTime] { stopTimes ?? schedule?.stopTimes ?? [] }

    /// How far the trip's run is from a time; zero while it is on the road.
    func seconds(from date: Date) -> TimeInterval {
        guard let start = calls.first?.scheduledDepartureDate ?? calls.first?.scheduledArrivalDate,
              let end = calls.last?.scheduledArrivalDate ?? calls.last?.scheduledDepartureDate else { return .infinity }
        return max(0, start.timeIntervalSince(date), date.timeIntervalSince(end))
    }
}

struct FutarSearchEntry: Decodable, Sendable {
    var stopIds: [String]?
    var routeIds: [String]?
}

struct FutarRouteEntry: Decodable, Sendable {
    struct Variant: Decodable, Sendable {
        var headsign: String?
        var direction: String?
        var stopIds: [String]?
    }

    var shortName: String?
    var variants: [Variant]?
}

struct FutarAlertEntry: Decodable, Sendable {
    var list: [FutarAlert]?
    var alertIds: [String]?
}

struct FutarAlert: Decodable, Sendable {
    /// `{"translations": {"hu": …}}`, or the older `{"value": …}`.
    struct Text: Decodable, Sendable {
        var value: String?
        var translations: [String: String?]?
        var someTranslation: String?

        var hungarian: String? {
            let known = translations?.compactMapValues { $0 }
            return known?["hu"] ?? value ?? someTranslation ?? known?.values.first
        }
    }

    struct Affected: Decodable, Sendable {
        var routeId: String?
        var stopId: String?
    }

    struct Window: Decodable, Sendable {
        var from: Int?
        var to: Int?
    }

    var id: String?
    var summary: Text?
    var header: Text?
    var description: Text?
    var url: Text?
    var severity: String?
    var start: Int?
    var end: Int?
    var routeIds: [String]?
    var stopIds: [String]?
    var allAffects: [Affected]?
    var activeWindows: [Window]?

    var domain: ServiceAlert {
        // The first part of a works in several parts may be over already.
        let window = activeWindows?.first { futarDate($0.to).map { $0 > Date() } ?? true } ?? activeWindows?.last
        return ServiceAlert(
            id: id ?? "",
            summary: (header ?? summary)?.hungarian?.plainText.startingWithCapital ?? "",
            description: description?.hungarian?.plainText ?? "",
            url: url?.hungarian,
            severity: AlertSeverity(api: severity),
            affectedRouteIds: routeIds ?? allAffects?.compactMap(\.routeId) ?? [],
            affectedStopIds: stopIds ?? allAffects?.compactMap(\.stopId) ?? [],
            activeFrom: futarDate(window?.from ?? start),
            activeTo: futarDate(window?.to ?? end)
        )
    }
}

extension String {
    /// "egyéb változás" is how some alerts are titled.
    public var startingWithCapital: String { prefix(1).uppercased() + dropFirst() }

    /// The text of a small HTML snippet: line breaks kept, tags dropped.
    var plainText: String {
        guard contains("<") || contains("&") else { return trimmed }
        var text = replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        for (pattern, replacement) in [
            ("(?i)<br\\s*/?>", "\n"), ("(?i)<li[^>]*>", "\n• "), ("(?i)</(p|div|ul|ol|h[1-6]|tr)>", "\n"), ("<[^>]+>", ""),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let entities = [
            "&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">",
            "&ndash;": "–", "&bdquo;": "„", "&rdquo;": "”", "&hellip;": "…", "&amp;": "&",
        ]
        // "M&#43;H", "&#x2B;"
        text.replace(/&#(x?)([0-9a-fA-F]{1,6});/) { code in
            UInt32(code.2, radix: code.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(code.0)
        }
        // The ampersand last, so "&amp;lt;" stays "&lt;".
        for (entity, character) in entities where entity != "&amp;" { text = text.replacingOccurrences(of: entity, with: character) }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: " *\n *", with: "\n", options: .regularExpression)
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression).trimmed
    }
}
