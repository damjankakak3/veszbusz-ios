import Foundation

public struct FavoriteRow: Hashable, Sendable {
    public var stopId: String
    public var stopName: String
    public var customName: String?
    public var addedAt: Int
    public var sortOrder: Int = 0
    /// Removed here, not yet known to the server.
    public var pendingRemoval: Bool = false
    var edits: FavoriteEdits = []

    /// The server takes no other id, and refuses the whole request over one: stations abroad have a colon in theirs.
    var isSendable: Bool { TransitStop.canBeFavorite(stopId) }

    /// This row again, on top of what somebody else has made of it since our last look, which is why the server left ours out.
    /// Nil when nothing of ours is missing from it.
    func over(_ theirs: FavoriteRow?) -> FavoriteRow? {
        // Once: a server that says no with everything in front of it means it.
        guard !edits.isEmpty, !edits.contains(.again) else { return nil }
        var row = theirs ?? self
        row.edits = []
        if pendingRemoval || theirs == nil {
            guard edits.contains(.presence), pendingRemoval == (theirs != nil) else { return nil }
            row = self
            row.edits = edits
        } else {
            let name = SyncFavorite(self).customName
            if edits.contains(.name), name != row.customName { (row.customName, _) = (name, row.edits.insert(.name)) }
            if edits.contains(.order), sortOrder != row.sortOrder { (row.sortOrder, _) = (sortOrder, row.edits.insert(.order)) }
            if row.edits.isEmpty { return nil }
        }
        row.edits.insert(.again)
        return row
    }
}

/// What was changed here since the server last agreed.
struct FavoriteEdits: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let name = Self(rawValue: 1), order = Self(rawValue: 2)
    /// Added or removed.
    static let presence = Self(rawValue: 4)
    /// Sent a second time, after the server had kept somebody else's change.
    static let again = Self(rawValue: 8)
}

extension TransitStop {
    /// Whether the account can keep it.
    public static func canBeFavorite(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 60 && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }
}

public struct PresetRow: Hashable, Sendable {
    public var id: String
    public var name: String
    public var startStop: PresetStopRef
    public var treeJson: String
    public var sortOrder: Int = 0
    public var updatedAt: Int
    public var deletedAt: Int? = nil
    public var pendingSync: Bool = false
    /// Only its place in the list was changed here. It goes up on top of the server's latest version, never with an old one.
    public var isMoved: Bool = false
}

public enum TripEvent: String, Sendable, Codable { case viewed = "VIEWED", boarded = "BOARDED" }

public struct TripHistoryRow: Hashable, Sendable {
    public var id: Int = 0
    public var type: String
    public var routeId: String? = nil
    public var routeShortName: String? = nil
    public var headsign: String? = nil
    public var stopId: String
    public var stopName: String
    public var tripId: String? = nil
    public var timestamp: Int
    public var distanceMeters: Int? = nil
    public var vehicleId: String? = nil
    public var vehicleLabel: String? = nil
    public var eventId: String? = UUID().uuidString.lowercased()
    public var needsSync: Bool = true

    /// The server's stable key of a row.
    public var syncKey: String { eventId ?? "\(type)|\(stopId)|\(timestamp)" }
}

public struct NamedCount: Hashable, Sendable {
    public var name: String
    public var count: Int
}

public struct VehicleCount: Hashable, Sendable {
    public var vehicleId: String
    public var label: String?
    public var routeShortNames: [String]
    public var count: Int
}

public struct VehicleRide: Hashable, Sendable {
    public var id: Int
    public var tripId: String?
    public var timestamp: Int
}

public enum DatabaseTable: Sendable, Hashable, CaseIterable { case stops, recents, favorites, presets, history }

/// "Nyugati pályaudvar (F01234)" as older clients stored it becomes the plain name.
public func strippingStopCode(_ name: String) -> String {
    name.replacingOccurrences(of: "\\s*\\([^)]*\\)$", with: "", options: .regularExpression).trimmed
}

/// SQLite GLOB pattern finding Hungarian names whatever the case or accents.
public func stopSearchPattern(_ query: String) -> String {
    "*" + query.folded.trimmed.map { character in
        switch character {
        case "a": "[aAáÁ]"
        case "e": "[eEéÉ]"
        case "i": "[iIíÍ]"
        case "o": "[oOóÓöÖőŐ]"
        case "u": "[uUúÚüÜűŰ]"
        case "a"..."z": "[\(character)\(character.uppercased())]"
        case "[": "[[]"
        case "*": "[*]"
        case "?": "[?]"
        default: character.isWhitespace ? "*" : String(character)
        }
    }.joined() + "*"
}

/// Everything kept on the phone: the stop list, recents, favourites, routines
/// and the ride log.
public actor Database {
    private let connection: SQLiteConnection
    private var observers: [UUID: (tables: Set<DatabaseTable>, continuation: AsyncStream<Void>.Continuation)] = [:]

    /// Rides that are being sent right now.
    private var uploading: Set<Int> = []

    public init(path: String?) throws {
        connection = try SQLiteConnection(path: path)
        try Self.migrate(connection)
    }

    /// Opens the file. One that is damaged beyond reading is put aside, and an empty one takes its place.
    static func opening(_ path: String) throws -> (database: Database, isNew: Bool) {
        do { return (try Database(path: path), false) } catch let error as SQLError where error.isDamage {
            let files = FileManager.default
            for part in ["", "-wal", "-shm"] where files.fileExists(atPath: path + part) {
                try? files.removeItem(atPath: path + ".damaged" + part)
                try files.moveItem(atPath: path + part, toPath: path + ".damaged" + part)
            }
            return (try Database(path: path), true)
        }
    }

    private static func migrate(_ db: SQLiteConnection) throws {
        let version = try db.run("PRAGMA user_version").first?.int("user_version") ?? 0
        for (index, step) in steps.enumerated() where version <= index {
            try db.transaction {
                for statement in step { try db.run(statement) }
                try db.run("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    /// One list of statements for each version of the schema.
    private static let steps = [
        [
            """
            CREATE TABLE stops (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, code TEXT, lat REAL NOT NULL,
            lon REAL NOT NULL, direction TEXT, wheelchairAccessible INTEGER NOT NULL, routeIds TEXT NOT NULL,
            routeShortNames TEXT NOT NULL, routeColors TEXT NOT NULL, locationType INTEGER NOT NULL)
            """,
            "CREATE INDEX stops_lat ON stops (lat)",
            "CREATE INDEX stops_lon ON stops (lon)",
            """
            CREATE TABLE recent_searches (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, searchedAt INTEGER NOT NULL,
            code TEXT, lat REAL NOT NULL, lon REAL NOT NULL, direction TEXT, wheelchairAccessible INTEGER NOT NULL,
            routeIds TEXT NOT NULL, routeShortNames TEXT NOT NULL, routeColors TEXT NOT NULL, locationType INTEGER NOT NULL)
            """,
            """
            CREATE TABLE favorite_stops (stopId TEXT PRIMARY KEY NOT NULL, stopName TEXT NOT NULL, customName TEXT,
            addedAt INTEGER NOT NULL, sortOrder INTEGER NOT NULL, pendingRemoval INTEGER NOT NULL DEFAULT 0)
            """,
            "CREATE TABLE favorite_sync_state (id INTEGER PRIMARY KEY NOT NULL, serverTime INTEGER NOT NULL)",
            """
            CREATE TABLE commute_presets (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, startStopId TEXT NOT NULL,
            startStopName TEXT NOT NULL, startLat REAL NOT NULL, startLon REAL NOT NULL, treeJson TEXT NOT NULL,
            sortOrder INTEGER NOT NULL, updatedAt INTEGER NOT NULL, deletedAt INTEGER, pendingSync INTEGER NOT NULL)
            """,
            """
            CREATE TABLE trip_history (id INTEGER PRIMARY KEY AUTOINCREMENT, type TEXT NOT NULL, routeId TEXT,
            routeShortName TEXT, headsign TEXT, stopId TEXT NOT NULL, stopName TEXT NOT NULL, tripId TEXT,
            timestamp INTEGER NOT NULL, distanceMeters INTEGER, vehicleId TEXT, vehicleLabel TEXT, eventId TEXT,
            needsSync INTEGER NOT NULL)
            """,
            "CREATE INDEX trip_history_vehicle ON trip_history (vehicleId)",
            "CREATE INDEX trip_history_event ON trip_history (eventId)",
        ],
        [
            // Merging looks old rides up by their time.
            "CREATE INDEX trip_history_time ON trip_history (timestamp)",
            // The server refuses every sync that has a ride without a stop.
            "DELETE FROM trip_history WHERE stopId = '' OR stopName = ''",
        ],
        ["ALTER TABLE favorite_stops ADD COLUMN edited INTEGER NOT NULL DEFAULT 0"],
    ]

    // MARK: Observing

    /// Fires once at the start and after every change to one of `tables`.
    public nonisolated func changes(_ tables: DatabaseTable...) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        continuation.yield()
        let id = UUID()
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        Task { await addObserver(id, Set(tables), continuation) }
        return stream
    }

    private func addObserver(_ id: UUID, _ tables: Set<DatabaseTable>, _ continuation: AsyncStream<Void>.Continuation) {
        observers[id] = (tables, continuation)
        // Whatever changed before this ran is picked up too.
        continuation.yield()
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func changed(_ table: DatabaseTable) {
        for observer in observers.values where observer.tables.contains(table) { observer.continuation.yield() }
    }

    @discardableResult
    private func write<T>(_ tables: DatabaseTable..., body: (SQLiteConnection) throws -> T) throws -> T {
        let result = try connection.transaction { try body(connection) }
        tables.forEach(changed)
        return result
    }

    // MARK: Stops

    private static let stopColumns =
        "id, name, code, lat, lon, direction, wheelchairAccessible, routeIds, routeShortNames, routeColors, locationType"

    private static func json(_ list: [String]) -> String {
        (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static func list(_ json: String?) -> [String] {
        guard let json, json.count > 2 else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    private static func arguments(_ stop: TransitStop) -> [any SQLConvertible] {
        [
            stop.id, stop.name, stop.code, stop.lat, stop.lon, stop.direction, stop.wheelchairAccessible,
            json(stop.routeIds), json(stop.routeShortNames), json(stop.routeColors), stop.locationType,
        ]
    }

    private static func stop(_ row: SQLRow) -> TransitStop {
        TransitStop(
            id: row.string("id") ?? "", name: row.string("name") ?? "", code: row.string("code"),
            lat: row.double("lat") ?? 0, lon: row.double("lon") ?? 0, direction: row.string("direction"),
            wheelchairAccessible: row.bool("wheelchairAccessible"), routeIds: list(row.string("routeIds")),
            routeShortNames: list(row.string("routeShortNames")), routeColors: list(row.string("routeColors")),
            locationType: row.int("locationType") ?? 0
        )
    }

    public func save(stops: [TransitStop]) throws {
        guard !stops.isEmpty else { return }
        try write(.stops) { db in
            for stop in stops {
                try db.run("INSERT OR REPLACE INTO stops (\(Self.stopColumns)) VALUES (?,?,?,?,?,?,?,?,?,?,?)", Self.arguments(stop))
            }
        }
    }

    /// The whole list as the server has it now. Stops that are gone leave the search, except those the rider keeps.
    public func replaceStops(_ stops: [TransitStop]) throws {
        let current = Set(stops.map(\.id))
        try write(.stops) { db in
            for stop in stops {
                try db.run("INSERT OR REPLACE INTO stops (\(Self.stopColumns)) VALUES (?,?,?,?,?,?,?,?,?,?,?)", Self.arguments(stop))
            }
            let known = try db.run(
                """
                SELECT id FROM stops WHERE id LIKE 'BKK_%' AND id NOT IN (SELECT stopId FROM favorite_stops)
                AND id NOT IN (SELECT id FROM recent_searches)
                """
            ).compactMap { $0.string("id") }
            let gone = known.filter { !current.contains($0) }
            // Half the city does not close in a day: then the answer was cut short.
            guard gone.count * 2 < known.count else { return }
            for id in gone { try db.run("DELETE FROM stops WHERE id = ?", [id]) }
        }
    }

    public func stop(_ id: String) throws -> TransitStop? {
        try connection.run("SELECT * FROM stops WHERE id = ?", [id]).first.map(Self.stop)
    }

    public func stops(_ ids: [String]) throws -> [String: TransitStop] {
        guard !ids.isEmpty else { return [:] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let rows = try connection.run("SELECT * FROM stops WHERE id IN (\(marks))", ids).map(Self.stop)
        return Dictionary(rows.map { ($0.id, $0) }) { $1 }
    }

    public func searchStops(_ query: String, limit: Int = 50) throws -> [TransitStop] {
        // Those kept from outside Budapest come from their own search. "Kossuth" is a street in every village around:
        // "Kossuth Lajos tér M" comes before "Abony, Kossuth Lajos út", which would fill the list alone.
        try connection.run(
            """
            SELECT * FROM stops WHERE name GLOB ? AND id NOT LIKE 'AREA_%' AND id NOT LIKE 'hkir_%' AND (code IS NULL OR code NOT LIKE 'CS%')
            ORDER BY CASE WHEN name LIKE '%, %' THEN 2 WHEN name GLOB ? THEN 0 ELSE 1 END, name LIMIT ?
            """, [stopSearchPattern(query), String(stopSearchPattern(query).dropFirst()), limit]
        ).map(Self.stop)
    }

    public func stops(near point: GeoPt, radius: Int, limit: Int = 20) throws -> [TransitStop] {
        let latSpan = Double(radius) / 111_000
        let lonSpan = latSpan / max(cos(point.lat.radians), 0.0001)
        return try connection.run(
            """
            SELECT * FROM stops WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?
            ORDER BY (lat - ?) * (lat - ?) + (lon - ?) * (lon - ?) LIMIT ?
            """,
            [
                point.lat - latSpan, point.lat + latSpan, point.lon - lonSpan, point.lon + lonSpan,
                point.lat, point.lat, point.lon, point.lon, limit,
            ]
        ).map(Self.stop).sorted { $0.distance(fromLat: point.lat, lon: point.lon) }
    }

    public var stopCount: Int { get throws { try connection.run("SELECT COUNT(*) AS n FROM stops").first?.int("n") ?? 0 } }

    public func anyStop(servingRoute shortName: String) throws -> TransitStop? {
        try connection.run("SELECT * FROM stops WHERE routeShortNames LIKE ? AND id NOT LIKE 'hkir_%' LIMIT 1", ["%\"\(shortName)\"%"]).first.map(Self.stop)
    }

    // MARK: Recent searches

    public func recents(limit: Int = 10) throws -> [(stop: TransitStop, searchedAt: Int)] {
        let rows = try connection.run("SELECT * FROM recent_searches ORDER BY searchedAt DESC LIMIT ?", [limit])
        let cached = try stops(rows.compactMap { $0.string("id") })
        return rows.map { row in
            var stop = Self.stop(row)
            // The stop list is fresher, but only when it carries the routes.
            if let known = cached[stop.id], !known.routeShortNames.isEmpty { stop = known }
            stop.name = strippingStopCode(stop.name)
            return (stop, row.int("searchedAt") ?? 0)
        }
    }

    /// Stops outside Budapest are not in the downloaded list: what is known of
    /// them is kept when the rider keeps them.
    private func remember(_ db: SQLiteConnection, _ stop: TransitStop) throws {
        guard isScheduledV2StopId(stop.id), stop.hasCoordinates else { return }
        try db.run(
            "INSERT OR REPLACE INTO stops (\(Self.stopColumns)) VALUES (?,?,?,?,?,?,?,?,?,?,?)", Self.arguments(stop)
        )
    }

    public func addRecent(_ stop: TransitStop, at time: Int = Date().epochMs, keep: Int = 10) throws {
        try write(.recents) { db in
            try remember(db, stop)
            try insertRecent(db, stop, at: time)
            try db.run(
                "DELETE FROM recent_searches WHERE id NOT IN (SELECT id FROM recent_searches ORDER BY searchedAt DESC LIMIT ?)",
                [keep]
            )
        }
    }

    private func insertRecent(_ db: SQLiteConnection, _ stop: TransitStop, at time: Int) throws {
        try db.run(
            "INSERT OR REPLACE INTO recent_searches (\(Self.stopColumns), searchedAt) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
            Self.arguments(stop) + [time]
        )
    }

    public func removeRecent(_ id: String) throws {
        try write(.recents) { try $0.run("DELETE FROM recent_searches WHERE id = ?", [id]) }
    }

    public func replaceRecents(_ recents: [(stop: TransitStop, searchedAt: Int)]) throws {
        try write(.recents) { db in
            try db.run("DELETE FROM recent_searches")
            for recent in recents { try insertRecent(db, recent.stop, at: recent.searchedAt) }
        }
    }

    // MARK: Favourites

    private static func favorite(_ row: SQLRow) -> FavoriteRow {
        FavoriteRow(
            stopId: row.string("stopId") ?? "", stopName: row.string("stopName") ?? "", customName: row.string("customName"),
            addedAt: row.int("addedAt") ?? 0, sortOrder: row.int("sortOrder") ?? 0, pendingRemoval: row.bool("pendingRemoval"),
            edits: FavoriteEdits(rawValue: row.int("edited") ?? 0)
        )
    }

    /// Removed ones included.
    public func favoritesForSync() throws -> [FavoriteRow] {
        try connection.run("SELECT * FROM favorite_stops ORDER BY sortOrder, addedAt DESC").map(Self.favorite)
    }

    public func favorites() throws -> [TransitStop] {
        let rows = try favoritesForSync().filter { !$0.pendingRemoval }
        let cached = try stops(rows.map(\.stopId))
        return rows.map { row in
            var stop = cached[row.stopId] ?? TransitStop(id: row.stopId, name: strippingStopCode(row.stopName), lat: 0, lon: 0)
            stop.customName = row.customName
            return stop
        }
    }

    public func isFavorite(_ stopId: String) throws -> Bool {
        try !connection.run("SELECT 1 FROM favorite_stops WHERE stopId = ? AND pendingRemoval = 0", [stopId]).isEmpty
    }

    private func insertFavorite(_ db: SQLiteConnection, _ row: FavoriteRow) throws {
        try db.run(
            """
            INSERT OR REPLACE INTO favorite_stops (stopId, stopName, customName, addedAt, sortOrder, pendingRemoval, edited)
            VALUES (?,?,?,?,?,?,?)
            """, [row.stopId, row.stopName, row.customName, row.addedAt, row.sortOrder, row.pendingRemoval, row.edits.rawValue]
        )
    }

    public func addFavorite(_ stop: TransitStop) throws {
        try write(.favorites) { db in
            try remember(db, stop)
            let last = try db.run("SELECT MAX(sortOrder) AS n FROM favorite_stops WHERE pendingRemoval = 0").first?.int("n") ?? 0
            try insertFavorite(db, FavoriteRow(
                stopId: stop.id, stopName: strippingStopCode(stop.name), customName: stop.customName,
                addedAt: Date().epochMs, sortOrder: last + 1, edits: stop.customName == nil ? .presence : [.presence, .name]
            ))
        }
    }

    /// Before the first sync the account's own list is not known here, and this says nothing about it.
    public func removeFavorite(_ stopId: String) throws {
        let isSynced = try favoritesCursor != nil
        try write(.favorites) {
            try $0.run(isSynced ? "UPDATE favorite_stops SET pendingRemoval = 1, edited = 4 WHERE stopId = ?" : "DELETE FROM favorite_stops WHERE stopId = ?", [stopId])
        }
    }

    public func renameFavorite(_ stopId: String, to name: String?) throws {
        try write(.favorites) {
            try $0.run("UPDATE favorite_stops SET customName = ?, edited = (edited & 7) | 1 WHERE stopId = ?", [name, stopId])
        }
    }

    public func reorderFavorites(_ stopIds: [String]) throws {
        try write(.favorites) { db in
            for (index, id) in stopIds.enumerated() {
                try db.run(
                    "UPDATE favorite_stops SET sortOrder = ?, edited = (edited & 7) | 2 WHERE stopId = ? AND sortOrder != ?", [index, id, index]
                )
            }
        }
    }

    public var favoritesCursor: Int? {
        get throws { try connection.run("SELECT serverTime FROM favorite_sync_state WHERE id = 1").first?.int("serverTime") }
    }

    /// Everything here belongs to another account from now on, which has not seen any of it: it goes up like something new.
    /// What was deleted under the old one is none of its business.
    public func moveToNewAccount() throws {
        try write(.favorites, .presets, .history) { db in
            for change in [
                "DELETE FROM favorite_sync_state", "DELETE FROM favorite_stops WHERE pendingRemoval = 1",
                "DELETE FROM commute_presets WHERE deletedAt IS NOT NULL", "UPDATE commute_presets SET pendingSync = 1",
                "UPDATE trip_history SET needsSync = 1",
            ] { try db.run(change) }
        }
    }

    /// Takes the server's merged list over, except for rows changed here since
    /// `sent` was read. Where the server kept somebody else's newer change, ours is laid over it to be sent once more.
    /// Returns whether something still waits to be sent.
    public func mergeFavorites(_ merged: [FavoriteRow], sent: [FavoriteRow], replaced: Bool, serverTime: Int?) throws -> Bool {
        let mergedIds = Set(merged.map(\.stopId))
        let before = Dictionary(sent.map { ($0.stopId, $0) }) { $1 }
        let now = Dictionary(try favoritesForSync().map { ($0.stopId, $0) }) { $1 }
        func untouched(_ id: String) -> Bool { now[id] == before[id] }
        // A first sync could not send these removals; they go with the next one.
        let waiting = Set(now.values.filter {
            $0.pendingRemoval && mergedIds.contains($0.stopId) && (!replaced || !untouched($0.stopId))
        }.map(\.stopId))
        let theirs = Dictionary(merged.map { ($0.stopId, $0) }) { $1 }
        let again = !replaced || serverTime == nil ? [:] : Dictionary(
            sent.filter { untouched($0.stopId) }.compactMap { row in row.over(theirs[row.stopId]).map { (row.stopId, $0) } }
        ) { $1 }
        return try write(.favorites) { db in
            for row in sent where (replaced || row.pendingRemoval) && !mergedIds.contains(row.stopId) && untouched(row.stopId)
                && again[row.stopId] == nil {
                try db.run("DELETE FROM favorite_stops WHERE stopId = ?", [row.stopId])
            }
            for row in merged where untouched(row.stopId) && !waiting.contains(row.stopId) && again[row.stopId] == nil {
                try insertFavorite(db, row)
            }
            for row in again.values { try insertFavorite(db, row) }
            if let serverTime {
                try db.run("INSERT OR REPLACE INTO favorite_sync_state (id, serverTime) VALUES (1, ?)", [serverTime])
            }
            return serverTime != nil && !(waiting.isEmpty && again.isEmpty)
        }
    }

    // MARK: Routines

    private static func preset(_ row: SQLRow) -> PresetRow {
        PresetRow(
            id: row.string("id") ?? "", name: row.string("name") ?? "",
            startStop: PresetStopRef(
                stopId: row.string("startStopId") ?? "", name: row.string("startStopName") ?? "",
                lat: row.double("startLat") ?? 0, lon: row.double("startLon") ?? 0
            ),
            treeJson: row.string("treeJson") ?? "[]", sortOrder: row.int("sortOrder") ?? 0,
            updatedAt: row.int("updatedAt") ?? 0, deletedAt: row.int("deletedAt"),
            pendingSync: row.int("pendingSync") == 1, isMoved: row.int("pendingSync") == 2
        )
    }

    public func presets() throws -> [CommutePreset] {
        try connection.run("SELECT * FROM commute_presets WHERE deletedAt IS NULL ORDER BY sortOrder, updatedAt DESC")
            .map(Self.preset).compactMap(CommutePreset.init(row:))
    }

    public func preset(_ id: String) throws -> CommutePreset? {
        try presetRow(id).flatMap { $0.deletedAt == nil ? CommutePreset(row: $0) : nil }
    }

    /// Deleted ones included.
    public func presetRow(_ id: String) throws -> PresetRow? {
        try connection.run("SELECT * FROM commute_presets WHERE id = ?", [id]).first.map(Self.preset)
    }

    public func pendingPresets(limit: Int = 50) throws -> [PresetRow] {
        try connection.run("SELECT * FROM commute_presets WHERE pendingSync = 1 ORDER BY updatedAt LIMIT ?", [limit]).map(Self.preset)
    }

    private func insertPreset(_ db: SQLiteConnection, _ row: PresetRow) throws {
        try db.run(
            """
            INSERT OR REPLACE INTO commute_presets (id, name, startStopId, startStopName, startLat, startLon, treeJson,
            sortOrder, updatedAt, deletedAt, pendingSync) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                row.id, row.name, row.startStop.stopId, row.startStop.name, row.startStop.lat, row.startStop.lon,
                row.treeJson, row.sortOrder, row.updatedAt, row.deletedAt, row.isMoved ? 2 : row.pendingSync ? 1 : 0,
            ]
        )
    }

    /// Always newer than the stored version, even with the clock set back.
    private func nextStamp(_ id: String) throws -> Int { max(Date().epochMs, (try presetRow(id)?.updatedAt ?? 0) + 1) }

    public func save(_ preset: CommutePreset) throws {
        var row = PresetRow(preset)
        // The editor knows nothing about the order of the list.
        if let old = try presetRow(preset.id) { row.sortOrder = old.sortOrder }
        row.updatedAt = try nextStamp(preset.id)
        row.pendingSync = true
        row.isMoved = false
        let saved = row
        try write(.presets) { try insertPreset($0, saved) }
    }

    /// Kept as a deleted row, or the next sync would hand the routine back.
    public func deletePreset(_ id: String) throws {
        let stamp = try nextStamp(id)
        try write(.presets) {
            try $0.run("UPDATE commute_presets SET deletedAt = ?, updatedAt = ?, pendingSync = 1 WHERE id = ?", [stamp, stamp, id])
        }
    }

    /// A new place is no newer version: with the time of now it would win over an edit another phone has not sent yet.
    public func reorderPresets(_ ids: [String]) throws {
        try write(.presets) { db in
            for (index, id) in ids.enumerated() {
                try db.run(
                    """
                    UPDATE commute_presets SET sortOrder = ?, updatedAt = CASE pendingSync WHEN 1 THEN updatedAt + 1 ELSE updatedAt END,
                    pendingSync = CASE pendingSync WHEN 1 THEN 1 ELSE 2 END WHERE id = ? AND sortOrder != ?
                    """, [index, id, index]
                )
            }
        }
    }

    public func movedPresetIds() throws -> [String] {
        try connection.run("SELECT id FROM commute_presets WHERE pendingSync = 2").compactMap { $0.string("id") }
    }

    /// The server's latest version of these is here now, so they can go up in their new places.
    public func sendMoved(_ ids: [String]) throws {
        try write(.presets) { db in
            for id in ids { try db.run("UPDATE commute_presets SET pendingSync = 1, updatedAt = updatedAt + 1 WHERE id = ? AND pendingSync = 2", [id]) }
        }
    }

    /// The server's changes, plus what it accepted of ours. A newer edit made here that it does not have yet is left alone.
    /// Everything else is as the server says, whatever the clocks of the phones.
    public func mergePresets(_ remote: [PresetRow], accepted: [PresetRow]) throws {
        let local = try Dictionary(uniqueKeysWithValues: Set(remote.map(\.id)).compactMap { id in try presetRow(id).map { (id, $0) } })
        try write(.presets) { db in
            for row in accepted {
                try db.run("UPDATE commute_presets SET pendingSync = 0 WHERE id = ? AND updatedAt = ?", [row.id, row.updatedAt])
            }
            for var row in remote {
                if let mine = local[row.id] {
                    let settled = accepted.contains { $0.id == mine.id && $0.updatedAt == mine.updatedAt }
                    if mine.pendingSync, !settled, mine.updatedAt > row.updatedAt { continue }
                    if mine.isMoved, row.deletedAt == nil { (row.sortOrder, row.isMoved) = (mine.sortOrder, true) }
                } else if row.deletedAt != nil {
                    continue
                }
                try insertPreset(db, row)
            }
        }
    }

    // MARK: Ride log

    private static func history(_ row: SQLRow) -> TripHistoryRow {
        TripHistoryRow(
            id: row.int("id") ?? 0, type: row.string("type") ?? "", routeId: row.string("routeId"),
            routeShortName: row.string("routeShortName"), headsign: row.string("headsign"),
            stopId: row.string("stopId") ?? "", stopName: row.string("stopName") ?? "", tripId: row.string("tripId"),
            timestamp: row.int("timestamp") ?? 0, distanceMeters: row.int("distanceMeters"),
            vehicleId: row.string("vehicleId"), vehicleLabel: row.string("vehicleLabel"),
            eventId: row.string("eventId"), needsSync: row.bool("needsSync")
        )
    }

    private func insertHistory(_ db: SQLiteConnection, _ row: TripHistoryRow, id: Int?) throws -> Int {
        try db.run(
            """
            INSERT OR REPLACE INTO trip_history (id, type, routeId, routeShortName, headsign, stopId, stopName, tripId,
            timestamp, distanceMeters, vehicleId, vehicleLabel, eventId, needsSync) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            [
                id, row.type, row.routeId, row.routeShortName, row.headsign, row.stopId, row.stopName, row.tripId,
                row.timestamp, row.distanceMeters, row.vehicleId, row.vehicleLabel, row.eventId, row.needsSync,
            ]
        )
        return db.lastInsertId
    }

    @discardableResult
    public func addHistory(_ row: TripHistoryRow) throws -> Int {
        try write(.history) { try insertHistory($0, row, id: nil) }
    }

    public func setDistance(_ id: Int, meters: Int) throws {
        try write(.history) {
            try $0.run(
                """
                UPDATE trip_history SET distanceMeters = ?, needsSync = 1
                WHERE id = ? AND (distanceMeters IS NULL OR distanceMeters < ?)
                """, [meters, id, meters]
            )
        }
    }

    /// Undoes a boarding that was a mistake, unless the server has it already or is just getting it.
    public func removeUnsyncedHistory(_ id: Int) throws -> Bool {
        guard !uploading.contains(id) else { return false }
        return try write(.history) {
            try $0.run("DELETE FROM trip_history WHERE id = ? AND needsSync = 1", [id])
            return $0.changes > 0
        }
    }

    /// The server refuses the whole request over one row without a stop, and the same rows would come again every time.
    private static let isSendable = "needsSync = 1 AND TRIM(stopId) != '' AND TRIM(stopName) != ''"

    /// On their way to the server from now on, until `mergeHistory` or `uploadEnded`.
    public func historyForSync(limit: Int) throws -> [TripHistoryRow] {
        let rows = try connection.run("SELECT * FROM trip_history WHERE \(Self.isSendable) ORDER BY timestamp, id LIMIT ?", [limit]).map(Self.history)
        uploading = Set(rows.map(\.id))
        return rows
    }

    public func uploadEnded() { uploading = [] }

    public var pendingHistoryCount: Int {
        get throws { try connection.run("SELECT COUNT(*) AS n FROM trip_history WHERE \(Self.isSendable)").first?.int("n") ?? 0 }
    }

    /// Merges the server's rows by their stable key and marks `sent` as synced.
    public func mergeHistory(_ remote: [TripHistoryRow], sent: [TripHistoryRow]) throws {
        defer { uploading = [] }
        guard !remote.isEmpty || !sent.isEmpty else { return }
        /// Random ids each phone gave to rides older than the id column.
        let migratedIdLength = 32
        let remoteIds = Set(remote.compactMap(\.eventId))
        try write(.history) { db in
            for row in remote.distinct(by: \.syncKey) {
                let candidates = try db.run(
                    "SELECT * FROM trip_history WHERE eventId = ? OR (type = ? AND stopId = ? AND timestamp = ?) ORDER BY id",
                    [row.eventId, row.type, row.stopId, row.timestamp]
                ).map(Self.history)
                let local = candidates.first { $0.syncKey == row.syncKey } ?? candidates.first { candidate in
                    guard let id = row.eventId else { return true }
                    guard id.count == migratedIdLength else { return false }
                    return candidate.eventId.map { $0.count == migratedIdLength && !remoteIds.contains($0) } ?? true
                }
                guard let local else {
                    _ = try insertHistory(db, row, id: nil)
                    continue
                }
                var merged = local.needsSync ? local : row
                merged.eventId = row.eventId ?? local.eventId
                merged.distanceMeters = [local.distanceMeters, row.distanceMeters].compactMap { $0 }.max()
                merged.vehicleId = row.vehicleId ?? local.vehicleId
                merged.vehicleLabel = row.vehicleLabel ?? local.vehicleLabel
                merged.needsSync = local.needsSync
                _ = try insertHistory(db, merged, id: local.id)
            }
            for row in sent {
                try db.run("UPDATE trip_history SET needsSync = 0 WHERE id = ? AND distanceMeters IS ?", [row.id, row.distanceMeters])
            }
        }
    }

    public func count(_ event: TripEvent, since: Int = 0) throws -> Int {
        try connection.run("SELECT COUNT(*) AS n FROM trip_history WHERE type = ? AND timestamp >= ?", [event.rawValue, since])
            .first?.int("n") ?? 0
    }

    public func boardings(since: Int = 0) throws -> [TripHistoryRow] {
        try connection.run("SELECT * FROM trip_history WHERE type = 'BOARDED' AND timestamp >= ? ORDER BY timestamp", [since]).map(Self.history)
    }

    public func topRoutes(limit: Int = 5) throws -> [NamedCount] {
        try connection.run(
            """
            SELECT routeShortName AS name, COUNT(*) AS n FROM trip_history
            WHERE type = 'BOARDED' AND routeShortName IS NOT NULL GROUP BY routeShortName ORDER BY n DESC LIMIT ?
            """, [limit]
        ).map { NamedCount(name: $0.string("name") ?? "", count: $0.int("n") ?? 0) }
    }

    /// By name: the platforms of one place count together.
    public func topStops(limit: Int = 5) throws -> [NamedCount] {
        try connection.run(
            """
            SELECT stopName AS name, COUNT(*) AS n FROM trip_history
            WHERE type = 'VIEWED' GROUP BY stopName ORDER BY n DESC LIMIT ?
            """, [limit]
        ).map { NamedCount(name: $0.string("name") ?? "", count: $0.int("n") ?? 0) }
    }

    public func rides(onVehicle id: String) throws -> [VehicleRide] {
        try connection.run(
            "SELECT id, tripId, timestamp FROM trip_history WHERE type = 'BOARDED' AND vehicleId = ? ORDER BY timestamp DESC", [id]
        ).map { VehicleRide(id: $0.int("id") ?? 0, tripId: $0.string("tripId"), timestamp: $0.int("timestamp") ?? 0) }
    }

    /// Vehicles ridden at least `minRides` times; one trip counts once.
    public func topVehicles(minRides: Int = 2, limit: Int = -1) throws -> [VehicleCount] {
        try connection.run(
            """
            SELECT vehicleId, MAX(vehicleLabel) AS label, GROUP_CONCAT(DISTINCT routeShortName) AS routes,
            COUNT(DISTINCT COALESCE(tripId, CAST(id AS TEXT)) || '|' || (timestamp / 43200000)) AS n
            FROM trip_history WHERE type = 'BOARDED' AND vehicleId IS NOT NULL
            GROUP BY vehicleId HAVING n >= ? ORDER BY n DESC, MAX(timestamp) DESC LIMIT ?
            """, [minRides, limit]
        ).map {
            VehicleCount(
                vehicleId: $0.string("vehicleId") ?? "", label: $0.string("label"),
                routeShortNames: ($0.string("routes") ?? "").split(separator: ",").map(String.init), count: $0.int("n") ?? 0
            )
        }
    }

    /// Everything that belongs to the account. The stop list stays.
    /// `onlyUploaded`: leaves everything and answers false when something has not reached the server yet.
    @discardableResult
    public func clearPersonalData(onlyUploaded: Bool = false) throws -> Bool {
        try write(.favorites, .recents, .presets, .history) { db in
            if onlyUploaded {
                let waiting = try db.run(
                    """
                    SELECT EXISTS(SELECT 1 FROM trip_history WHERE \(Self.isSendable))
                    OR EXISTS(SELECT 1 FROM commute_presets WHERE pendingSync != 0) AS n
                    """
                ).first?.bool("n") ?? false
                if waiting { return false }
            }
            for table in ["favorite_stops", "favorite_sync_state", "recent_searches", "commute_presets", "trip_history"] {
                try db.run("DELETE FROM \(table)")
            }
            return true
        }
    }
}

// MARK: Routine tree JSON, the format shared with the server and the Android app

private struct PresetLegJSON: Codable {
    struct Route: Codable {
        var shortName: String
        var routeId: String?
        var color: String?
    }

    var id: String
    var boardStopId: String
    var boardStopName: String
    var boardLat: Double?
    var boardLon: Double?
    var alightStopId: String
    var alightStopName: String
    var alightLat: Double?
    var alightLon: Double?
    var routes: [Route]?
    var next: [PresetLegJSON]?

    init(_ leg: PresetLeg) {
        id = leg.id
        boardStopId = leg.boardStop.stopId
        boardStopName = leg.boardStop.name
        boardLat = leg.boardStop.lat
        boardLon = leg.boardStop.lon
        alightStopId = leg.alightStop.stopId
        alightStopName = leg.alightStop.name
        alightLat = leg.alightStop.lat
        alightLon = leg.alightStop.lon
        routes = leg.allowedRoutes.map { Route(shortName: $0.shortName, routeId: $0.routeId, color: $0.color) }
        next = leg.next.map(PresetLegJSON.init)
    }

    var leg: PresetLeg {
        PresetLeg(
            id: id,
            boardStop: PresetStopRef(stopId: boardStopId, name: boardStopName, lat: boardLat ?? 0, lon: boardLon ?? 0),
            alightStop: PresetStopRef(stopId: alightStopId, name: alightStopName, lat: alightLat ?? 0, lon: alightLon ?? 0),
            allowedRoutes: (routes ?? []).map { PresetRouteRef(shortName: $0.shortName, routeId: $0.routeId, color: $0.color) },
            next: (next ?? []).map(\.leg)
        )
    }
}

extension CommutePreset {
    public init?(row: PresetRow) {
        guard let legs = try? JSONDecoder().decode([PresetLegJSON].self, from: Data(row.treeJson.utf8)) else { return nil }
        self.init(
            id: row.id, name: row.name, startStop: row.startStop, legs: legs.map(\.leg),
            sortOrder: row.sortOrder, updatedAt: row.updatedAt
        )
    }

    public var treeJson: String {
        (try? JSONEncoder().encode(legs.map(PresetLegJSON.init))).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

extension PresetRow {
    public init(_ preset: CommutePreset) {
        self.init(
            id: preset.id, name: preset.name, startStop: preset.startStop, treeJson: preset.treeJson,
            sortOrder: preset.sortOrder, updatedAt: preset.updatedAt
        )
    }
}
