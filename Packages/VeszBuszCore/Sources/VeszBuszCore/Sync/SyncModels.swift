import Foundation

// Wire format of POST user/sync, shared with the Android app.

struct SyncRequest: Encodable, Sendable {
    var email: String?
    var display_name: String?
    /// Left out when this phone has not seen the server's list yet.
    var favorites: [SyncFavorite]?
    var replaceFavorites = false
    var lastSyncAt: Int?
    var reason: String
    var tripHistory: [SyncRide]?
    var tripHistoryAfterId: Int?
    var tripHistoryAfterChangeRevision: Int?
    var recentSearches: [SyncRecent]?
    var replaceRecentSearches = false
    var recentSearchesLastSyncAt: Int?
    /// Left out when no routine changed.
    var presets: [SyncPreset]?
    var presetsSince: Int?
    var presetsSinceId: String?
    var presetsAfterRevision: Int?
}

struct SyncResponse: Decodable, Sendable {
    var success: Bool?
    var error: String?
    var favorites: LenientList<SyncFavorite>?
    var tripHistory: LenientList<SyncRide>?
    var tripHistoryRecent: LenientList<SyncRide>?
    var tripHistoryChanged: LenientList<SyncRide>?
    var tripHistoryNextId: Int?
    var tripHistoryNextChangeRevision: Int?
    var tripHistoryHasMore: Bool?
    var tripHistoryChangesHasMore: Bool?
    var recentSearches: LenientList<SyncRecent>?
    var presets: LenientList<SyncPreset>?
    var presetsCursor: Int?
    var presetsCursorId: String?
    var presetsNextRevision: Int?
    var presetsTruncated: Bool?
    var acceptedPresetIds: [String]?
    var conflictedPresetIds: [String]?
    var rejectedPresetIds: [String]?
    var serverTime: Int?

    /// Nil when one of them could not be read: a favourite missing from the list reads as one removed.
    var knownFavorites: [SyncFavorite]? { favorites.flatMap { $0.isWhole ? $0.values : nil } }
}

struct SyncFavorite: Codable, Hashable, Sendable {
    var stopId: String
    var stopName: String
    var customName: String?
    var addedAt: Int
    var sortOrder: Int?

    init(_ row: FavoriteRow) {
        stopId = row.stopId
        stopName = row.stopName
        // The server refuses the whole request over one longer name.
        var name = row.customName ?? ""
        while name.utf16.count > Self.maxNameLength { name.removeLast() }
        customName = name.nonBlank
        addedAt = row.addedAt
        sortOrder = row.sortOrder
    }

    static let maxNameLength = 80

    var row: FavoriteRow {
        FavoriteRow(
            stopId: stopId, stopName: strippingStopCode(stopName), customName: customName, addedAt: addedAt, sortOrder: sortOrder ?? 0
        )
    }
}

struct SyncRide: Codable, Hashable, Sendable {
    var eventId: String?
    var type: String
    var routeId: String?
    var routeShortName: String?
    var headsign: String?
    var stopId: String
    var stopName: String
    var tripId: String?
    var timestamp: Int
    var distanceMeters: Int?
    var vehicleId: String?
    var vehicleLabel: String?

    init(_ row: TripHistoryRow) {
        eventId = row.eventId
        type = row.type
        routeId = row.routeId
        routeShortName = row.routeShortName
        headsign = row.headsign
        stopId = row.stopId
        stopName = row.stopName
        tripId = row.tripId
        timestamp = row.timestamp
        distanceMeters = row.distanceMeters
        vehicleId = row.vehicleId
        vehicleLabel = row.vehicleLabel
    }

    var row: TripHistoryRow {
        TripHistoryRow(
            type: type, routeId: routeId, routeShortName: routeShortName, headsign: headsign, stopId: stopId, stopName: stopName,
            tripId: tripId, timestamp: timestamp, distanceMeters: distanceMeters, vehicleId: vehicleId, vehicleLabel: vehicleLabel,
            eventId: eventId, needsSync: false
        )
    }
}

struct SyncRecent: Codable, Hashable, Sendable {
    var stopId: String
    var stopName: String
    var searchedAt: Int
    var code: String?
    var lat: Double?
    var lon: Double?
    var direction: String?
    var locationType: Int?
    var routeShortNames: [String]?
    var routeColors: [String]?

    init(_ stop: TransitStop, searchedAt: Int) {
        stopId = stop.id
        stopName = strippingStopCode(stop.name)
        self.searchedAt = searchedAt
        code = stop.code
        lat = stop.lat
        lon = stop.lon
        direction = stop.direction
        locationType = stop.locationType
        routeShortNames = stop.routeShortNames
        routeColors = stop.routeColors
    }

    var stop: TransitStop {
        TransitStop(
            id: stopId, name: strippingStopCode(stopName), code: code, lat: lat ?? 0, lon: lon ?? 0, direction: direction,
            routeShortNames: routeShortNames ?? [], routeColors: routeColors ?? [], locationType: locationType ?? 0
        )
    }
}

struct SyncPreset: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var startStopId: String
    var startStopName: String
    var startLat: Double?
    var startLon: Double?
    var treeJson: String
    var sortOrder: Int?
    var updatedAt: Int
    var deletedAt: Int?

    init(_ row: PresetRow) {
        id = row.id
        name = row.name
        startStopId = row.startStop.stopId
        startStopName = row.startStop.name
        startLat = row.startStop.lat
        startLon = row.startStop.lon
        treeJson = row.treeJson
        sortOrder = row.sortOrder
        updatedAt = row.updatedAt
        deletedAt = row.deletedAt
    }

    var row: PresetRow {
        PresetRow(
            id: id, name: name,
            startStop: PresetStopRef(stopId: startStopId, name: startStopName, lat: startLat ?? 0, lon: startLon ?? 0),
            treeJson: treeJson, sortOrder: sortOrder ?? 0, updatedAt: updatedAt, deletedAt: deletedAt
        )
    }
}
