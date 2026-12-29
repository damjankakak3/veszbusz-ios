import Foundation
import Testing
@testable import VeszBuszCore

private let user = AccountUser(uid: "u1", email: "rider@example.com", name: "Teszt Elek")

/// Keeps one account the way the backend does: whoever writes over something they have not seen yet is not listened to.
private actor Cloud {
    private struct Favorite {
        var fields: [String: Any]
        var updatedAt: Int
        var isDeleted = false
    }

    private var favorites: [String: Favorite] = [:]
    private var presets: [String: (fields: [String: Any], revision: Int)] = [:]
    private var rides: [[String: Any]] = []
    private var time = 5_000
    private var refuse: HTTPResult?

    func set(refuse: HTTPResult?) { self.refuse = refuse }
    func seed(favorite id: String, name: String) {
        favorites[id] = Favorite(fields: ["stopId": id, "stopName": name, "addedAt": 1, "sortOrder": 0], updatedAt: time)
    }
    func seed(preset row: PresetRow) {
        _ = store(preset: try! JSONSerialization.jsonObject(with: JSONEncoder().encode(SyncPreset(row))) as! [String: Any])
    }
    func seed(ride id: String) { rides.append(["eventId": id, "type": "BOARDED", "stopId": "S", "stopName": "Kör", "timestamp": 1, "id": rides.count + 1]) }

    private func store(favorites sent: [[String: Any]], seenUntil cursor: Int?, replaces: Bool) {
        func same(_ a: [String: Any], _ b: [String: Any]) -> Bool {
            a["customName"] as? String == b["customName"] as? String && a["sortOrder"] as? Int == b["sortOrder"] as? Int
        }
        for row in sent {
            let id = row["stopId"] as! String
            if let old = favorites[id] {
                if old.isDeleted || !same(old.fields, row), let cursor, old.updatedAt > cursor { continue }
                if !old.isDeleted, same(old.fields, row) { continue }
            }
            favorites[id] = Favorite(fields: row, updatedAt: time)
        }
        guard replaces else { return }
        let ids = Set(sent.map { $0["stopId"] as! String })
        for (id, row) in favorites where !row.isDeleted && !ids.contains(id) && row.updatedAt <= cursor ?? .max {
            favorites[id] = Favorite(fields: row.fields, updatedAt: time, isDeleted: true)
        }
    }

    /// Whether this is what the server has now.
    private func store(preset: [String: Any]) -> Bool {
        let id = preset["id"] as! String
        if let old = presets[id], old.fields["updatedAt"] as! Int >= preset["updatedAt"] as! Int {
            return NSDictionary(dictionary: old.fields).isEqual(to: preset)
        }
        presets[id] = (preset, (presets.values.map(\.revision).max() ?? 0) + 1)
        return true
    }

    func handle(_ request: FakeServer.Request) -> HTTPResult {
        if let refuse { return refuse }
        let fields = request.fields
        time += 1_000
        if let sent = fields["favorites"] as? [[String: Any]] {
            store(favorites: sent, seenUntil: fields["lastSyncAt"] as? Int, replaces: fields["replaceFavorites"] as? Bool == true)
        }
        for ride in fields["tripHistory"] as? [[String: Any]] ?? [] where !rides.contains(where: { $0["eventId"] as? String == ride["eventId"] as? String }) {
            rides.append(ride)
        }
        let sent = (fields["presets"] as? [[String: Any]] ?? []).map { (id: $0["id"] as! String, isStored: store(preset: $0)) }
        let seen = fields["presetsAfterRevision"] as? Int ?? 0
        let news = presets.values.filter { $0.revision > seen }.sorted { $0.revision < $1.revision }
        let after = fields["tripHistoryAfterId"] as? Int ?? rides.count
        let page = Array(rides.dropFirst(after).prefix(2))
        return .json([
            "success": true, "favorites": favorites.values.filter { !$0.isDeleted }.map(\.fields), "serverTime": time, "tripHistory": page,
            "tripHistoryNextId": after + page.count, "tripHistoryHasMore": after + page.count < rides.count,
            "presets": news.map(\.fields), "presetsNextRevision": news.last?.revision ?? seen,
            "acceptedPresetIds": sent.filter(\.isStored).map(\.id), "conflictedPresetIds": sent.filter { !$0.isStored }.map(\.id),
        ])
    }

    var favoriteIds: [String] { favorites.filter { !$0.value.isDeleted }.keys.sorted() }
    func customName(_ id: String) -> String? { favorites[id]?.fields["customName"] as? String }
    var presetIds: [String] { presets.keys.sorted() }
    var presetNames: [String] { presets.values.compactMap { $0.fields["name"] as? String }.sorted() }
    /// In the order of the list.
    var presetOrder: [String] {
        presets.values.sorted { $0.fields["sortOrder"] as? Int ?? 0 < $1.fields["sortOrder"] as? Int ?? 0 }.compactMap { $0.fields["name"] as? String }
    }
    func isPresetDeleted(_ id: String) -> Bool { presets[id]?.fields["deletedAt"] is Int }
    var rideCount: Int { rides.count }
}

private struct SignedIn: TokenProvider {
    func idToken(forceRefresh: Bool) async throws -> String? { "token" }
}

@MainActor
private struct Phone {
    let cloud: Cloud
    let server: FakeServer
    let database: Database
    let store = MemoryStore()
    let account: Account
    let engine: SyncEngine
    let clock = VirtualClock()

    init(_ cloud: Cloud = Cloud()) throws {
        self.cloud = cloud
        server = FakeServer { await cloud.handle($0) }
        database = try Database(path: nil)
        let secrets = MemoryStore()
        struct Saved: Encodable { var user: AccountUser; var refreshToken: String }
        secrets.setValue("account", Saved(user: user, refreshToken: "r"))
        account = Account(FirebaseAuth(config: testConfig.firebase, transport: server, secrets: secrets), isAvailable: true)
        engine = SyncEngine(
            database: database, backend: BackendClient(config: testConfig, transport: server, tokens: SignedIn()),
            account: account, store: store, clock: clock.clock
        )
    }

    var favoriteIds: [String] { get async throws { try await database.favorites().map(\.id).sorted() } }
    /// Right after an edit.
    func push() async {
        engine.schedulePush()
        await clock.advance(seconds: 6)
    }
}

extension TimedTests {
    @MainActor @Suite struct SyncTests {
        @Test func firstSyncNeverReplacesTheServersListAndThenSendsTheRest() async throws {
            let phone = try Phone()
            await phone.cloud.seed(favorite: "server", name: "Szerver tér")
            try await phone.database.addFavorite(makeStop("local", 47.5, 19))

            #expect(await phone.engine.sync())
            let first = phone.server.requests[0].fields
            #expect(first["replaceFavorites"] as? Bool == false)
            #expect(first["favorites"] == nil)
            #expect(try await phone.favoriteIds == ["local", "server"])

            await phone.clock.advance(seconds: 2)
            #expect(await phone.cloud.favoriteIds == ["local", "server"])
        }

        @Test func aRemovedFavouriteIsRemovedOnTheServerToo() async throws {
            let phone = try Phone()
            await phone.cloud.seed(favorite: "a", name: "A")
            await phone.cloud.seed(favorite: "b", name: "B")
            await phone.engine.sync()
            try await phone.database.removeFavorite("a")
            #expect(try await phone.favoriteIds == ["b"])
            phone.engine.schedulePush()
            await phone.clock.advance(seconds: 2)
            #expect(await phone.cloud.favoriteIds == ["b"])
            #expect(try await phone.database.favoritesForSync().map(\.stopId) == ["b"])
        }

        @Test func anAnswerWithoutFavouritesDoesNotEmptyTheList() async throws {
            let phone = try Phone()
            await phone.cloud.seed(favorite: "a", name: "A")
            await phone.engine.sync()
            #expect(try await phone.favoriteIds == ["a"])
            phone.server.handler = { _ in .json(["success": true, "serverTime": 99]) }
            await phone.engine.sync()
            #expect(try await phone.favoriteIds == ["a"])
        }

        /// A row that cannot be read is missing from the list, which is not the same as removed.
        @Test func aFavouriteThatCannotBeReadRemovesNothing() async throws {
            let phone = try Phone()
            await phone.cloud.seed(favorite: "a", name: "A")
            await phone.cloud.seed(favorite: "b", name: "B")
            await phone.engine.sync()
            phone.server.handler = { _ in
                .json([
                    "success": true, "serverTime": 99_000,
                    "favorites": [["stopId": "a", "stopName": "A", "addedAt": 1, "sortOrder": 0], ["stopId": 7]],
                ])
            }
            #expect(await phone.engine.sync())
            #expect(try await phone.favoriteIds.sorted() == ["a", "b"])
        }

        @Test func aLongLogLeavesTheServerTimeToBreathe() async throws {
            let phone = try Phone()
            for index in 0..<18 { await phone.cloud.seed(ride: "e\(index)") }
            let start = phone.clock.nowMs
            var answer: Bool?
            Task { answer = await phone.engine.sync() }
            // The database works in real time, so the pause may not have begun yet when the clock moves.
            for _ in 0..<2_000 where answer == nil { await phone.clock.advance(seconds: 1) }
            #expect(answer == true)
            #expect(phone.clock.nowMs - start >= 13_000)
            #expect(try await phone.database.count(.boarded) == 18)
        }

        /// The answer got lost on the way: the account may be gone already, so nothing is sent until that is known.
        @Test func anAccountDeletionCutOffIsSeenThrough() async throws {
            let phone = try Phone()
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            phone.server.handler = { _ in throw URLError(.networkConnectionLost) }
            await #expect(throws: (any Error).self) { try await phone.engine.deleteAccount() }
            #expect(phone.account.isSignedIn)
            phone.server.handler = { request in
                if request.path.contains("/token") { return .json(#"{"id_token":"t","refresh_token":"r2","expires_in":"3600"}"#) }
                return .json(#"{"success":true}"#)
            }
            let before = phone.server.requests.count
            #expect(await phone.engine.sync() == false)
            #expect(phone.server.requests.count == before)
            await phone.engine.syncOnForeground()
            #expect(phone.account.user == nil)
            #expect(try await phone.favoriteIds == [])
        }

        /// Starred and taken back before signing in: the account keeps its own.
        @Test func whatWasRemovedBeforeTheFirstSyncStaysInTheAccount() async throws {
            let phone = try Phone()
            await phone.cloud.seed(favorite: "a", name: "A")
            try await phone.database.addFavorite(makeStop("a", 47.5, 19))
            try await phone.database.removeFavorite("a")
            #expect(try await phone.favoriteIds.isEmpty)
            await phone.engine.sync()
            await phone.clock.advance(seconds: 2)
            #expect(await phone.cloud.favoriteIds == ["a"])
            #expect(try await phone.favoriteIds == ["a"])
        }

        @Test func historyArrivesPageByPage() async throws {
            let phone = try Phone()
            for index in 0..<5 { await phone.cloud.seed(ride: "e\(index)") }
            #expect(await phone.engine.sync())
            #expect(try await phone.database.count(.boarded) == 5)
            let count = phone.server.requests.count
            await phone.engine.sync()
            #expect(phone.server.requests.count == count + 1) // the cursor remembers
        }

        @Test func routinesTravelBothWaysAndTheNewerEditStays() async throws {
            let phone = try Phone()
            let start = PresetStopRef(stopId: "a", name: "A", lat: 47.5, lon: 19), end = PresetStopRef(stopId: "b", name: "B", lat: 47.6, lon: 19)
            let ride = PresetLeg(id: "l", boardStop: start, alightStop: end, allowedRoutes: [.init(shortName: "7E", routeId: "r")])
            var work = CommutePreset(id: "work", name: "Munka", startStop: start, legs: [ride], updatedAt: 10)
            await phone.cloud.seed(preset: PresetRow(work))
            #expect(await phone.engine.sync())
            #expect(try await phone.database.presets() == [work])

            work.name = "Iroda"
            try await phone.database.save(work)
            try await phone.database.save(CommutePreset(id: "home", name: "Haza", startStop: end, legs: [ride]))
            await phone.engine.sync()
            await phone.clock.advance(seconds: 2)
            #expect(await phone.cloud.presetIds == ["home", "work"])
            #expect(await phone.cloud.presetNames == ["Haza", "Iroda"])
            #expect(try await phone.database.pendingPresets().isEmpty)
            #expect(try await phone.database.presets().map(\.name).sorted() == ["Haza", "Iroda"])

            try await phone.database.deletePreset("home")
            await phone.engine.sync()
            await phone.clock.advance(seconds: 2)
            #expect(await phone.cloud.isPresetDeleted("home"))
            #expect(try await phone.database.presets().map(\.name) == ["Iroda"])
        }

        /// The server keeps the newer edit and says so only once. A phone with its own older one used to stay behind for good.
        @Test func twoPhonesEndUpWithTheSameRoutine() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            let start = PresetStopRef(stopId: "a", name: "A", lat: 47.5, lon: 19)
            let ride = PresetLeg(id: "l", boardStop: start, alightStop: start, allowedRoutes: [.init(shortName: "7E", routeId: "r")])
            var work = CommutePreset(id: "work", name: "Munka", startStop: start, legs: [ride])
            try await one.database.save(work)
            #expect(await one.engine.sync())
            #expect(await two.engine.sync())
            // Edited offline on one, then on the other, which is sooner on the network.
            work.name = "Iroda"
            try await one.database.save(work)
            work.name = "Gyár"
            try await Task.sleep(for: .milliseconds(3))
            try await two.database.save(work)
            #expect(await two.engine.sync())
            #expect(await one.engine.sync())
            #expect(try await one.database.presets().map(\.name) == ["Gyár"])
            #expect(try await one.database.pendingPresets().isEmpty)
            #expect(await one.cloud.presetNames == ["Gyár"])

            // An older edit whose answer has been let pass already.
            var stale = try #require(try await one.database.presetRow("work"))
            (stale.name, stale.updatedAt, stale.pendingSync) = ("Régi", stale.updatedAt - 1, true)
            try await one.database.mergePresets([stale], accepted: [])
            #expect(try await one.database.pendingPresets().count == 1)
            #expect(await one.engine.sync())
            #expect(try await one.database.presets().map(\.name) == ["Gyár"])
            #expect(one.engine.lastError == nil)
        }

        /// Dragging the list sent every routine whole, old ones over newer ones.
        @Test func movingARoutineDoesNotBringItsOldVersionBack() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            let start = PresetStopRef(stopId: "a", name: "A", lat: 47.5, lon: 19)
            let ride = PresetLeg(id: "l", boardStop: start, alightStop: start, allowedRoutes: [.init(shortName: "7E", routeId: "r")])
            var work = CommutePreset(id: "work", name: "Munka", startStop: start, legs: [ride])
            try await one.database.save(work)
            try await one.database.save(CommutePreset(id: "home", name: "Haza", startStop: start, legs: [ride]))
            try await one.database.reorderPresets(["home", "work"])
            #expect(await one.engine.sync())
            #expect(await two.engine.sync())
            work.name = "Iroda"
            try await two.database.save(work)
            #expect(await two.engine.sync())

            try await one.database.reorderPresets(["work", "home"])
            #expect(try await one.database.pendingPresets().isEmpty)
            await one.push()
            // First the server's latest, then the new places. On a busy computer the clock is ahead of the second one.
            await one.clock.advance(seconds: 6)
            #expect(await one.cloud.presetOrder == ["Iroda", "Haza"])
            #expect(try await one.database.presets().map(\.name) == ["Iroda", "Haza"])
            #expect(try await one.database.movedPresetIds().isEmpty)
            #expect(await two.engine.sync())
            #expect(try await two.database.presets().map(\.name) == ["Iroda", "Haza"])
        }

        /// Dragged later than the other phone's edit, which had no network until then.
        @Test func movingARoutineDoesNotBeatAnEarlierEdit() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            let start = PresetStopRef(stopId: "a", name: "A", lat: 47.5, lon: 19)
            let ride = PresetLeg(id: "l", boardStop: start, alightStop: start, allowedRoutes: [.init(shortName: "7E", routeId: "r")])
            var work = CommutePreset(id: "work", name: "Munka", startStop: start, legs: [ride])
            try await one.database.save(work)
            try await one.database.save(CommutePreset(id: "home", name: "Haza", startStop: start, legs: [ride]))
            try await one.database.reorderPresets(["home", "work"])
            #expect(await one.engine.sync())
            #expect(await two.engine.sync())

            try await Task.sleep(for: .milliseconds(5))
            work.name = "Iroda"
            try await two.database.save(work)
            try await Task.sleep(for: .milliseconds(5))
            try await one.database.reorderPresets(["work", "home"])
            await one.push()
            #expect(await one.cloud.presetOrder == ["Munka", "Haza"])

            #expect(await two.engine.sync())
            #expect(await one.engine.sync())
            #expect(await one.cloud.presetNames == ["Haza", "Iroda"])
            #expect(try await one.database.presets().map(\.name).sorted() == ["Haza", "Iroda"])
            #expect(try await two.database.presets().map(\.name).sorted() == ["Haza", "Iroda"])
        }

        /// The server does not take an edit of a row somebody else has changed meanwhile, and its answer took ours away.
        @Test func aFavouriteEditedOnTwoPhonesKeepsBothChanges() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            for id in ["a", "b", "c"] { try await one.database.addFavorite(makeStop(id, 47.5, 19)) }
            #expect(await one.engine.sync())
            await one.push()
            #expect(await two.engine.sync())
            #expect(try await two.favoriteIds == ["a", "b", "c"])

            try await two.database.reorderFavorites(["c", "b", "a"])
            await two.push()
            try await one.database.renameFavorite("a", to: "Munka")
            try await one.database.removeFavorite("c")
            await one.push()
            #expect(await one.cloud.customName("a") == "Munka")
            #expect(await one.cloud.favoriteIds == ["a", "b"])
            let mine = try await one.database.favorites()
            #expect(mine.map(\.id) == ["b", "a"])
            #expect(mine.last?.customName == "Munka")
            #expect(try await one.database.favoritesForSync().allSatisfy { $0.edits.isEmpty && !$0.pendingRemoval })
            await two.push()
            #expect(try await two.database.favorites() == mine)
        }

        @Test func theLaterNameStays() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            try await one.database.addFavorite(makeStop("a", 47.5, 19))
            #expect(await one.engine.sync())
            await one.push()
            #expect(await two.engine.sync())
            try await one.database.renameFavorite("a", to: "Munka")
            await one.push()
            // Not touched here: what the other one says is simply taken over.
            await two.push()
            #expect(try await two.database.favorites().first?.customName == "Munka")
            try await two.database.renameFavorite("a", to: nil)
            await two.push()
            #expect(await one.cloud.customName("a") == nil)
        }

        /// A station abroad has a colon in its id, and one such star stopped every sync.
        @Test func aStarTheServerCannotTakeStaysHereAndBlocksNothing() async throws {
            let phone = try Phone()
            #expect(await phone.engine.sync())
            try await phone.database.addFavorite(makeStop("oebb:123", 48, 16))
            try await phone.database.addFavorite(makeStop("a", 47.5, 19))
            await phone.push()
            #expect(await phone.engine.sync())
            #expect(await phone.cloud.favoriteIds == ["a"])
            #expect(try await phone.favoriteIds == ["a", "oebb:123"])
            #expect(TransitStop.canBeFavorite("BKK_F02788") && !TransitStop.canBeFavorite("oebb:123") && !TransitStop.canBeFavorite(""))
        }

        /// The first thing after signing in is an edit: the account's own names are looked at before anything is written.
        @Test func anEditBeforeTheFirstLookWritesOverNothing() async throws {
            let one = try Phone(), two = try Phone(one.cloud)
            try await one.database.addFavorite(makeStop("a", 47.5, 19))
            #expect(await one.engine.sync())
            await one.push()
            try await one.database.renameFavorite("a", to: "Munka")
            await one.push()
            try await two.database.addFavorite(makeStop("a", 47.5, 19))
            try await two.database.addFavorite(makeStop("b", 47.5, 19))
            await two.push()
            #expect(await one.cloud.customName("a") == "Munka")
            #expect(await one.cloud.favoriteIds == ["a", "b"])
            #expect(try await two.database.favorites().first { $0.id == "a" }?.customName == "Munka")
        }

        /// The server may have deleted the account already. Offline at the next look is no reason to upload everything again.
        @Test func anAccountDeletionStaysOpenWhileOffline() async throws {
            let phone = try Phone()
            phone.server.handler = { _ in throw URLError(.networkConnectionLost) }
            await #expect(throws: (any Error).self) { try await phone.engine.deleteAccount() }
            phone.server.handler = { _ in throw URLError(.notConnectedToInternet) }
            await phone.engine.syncOnForeground()
            let cloud = phone.cloud
            phone.server.handler = { await cloud.handle($0) }
            #expect(await phone.engine.sync() == false)
            #expect(phone.account.isSignedIn)
        }

        @Test func aFailedSyncChangesNothingAndTheEditGoesOutLater() async throws {
            let phone = try Phone()
            await phone.engine.sync()
            await phone.cloud.set(refuse: .json(#"{"error":"D1 is busy"}"#, status: 500))
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            phone.engine.schedulePush()
            await phone.clock.advance(seconds: 2)
            #expect(try await phone.favoriteIds == ["x"])
            #expect(await phone.cloud.favoriteIds == [])
            await phone.cloud.set(refuse: nil)
            await phone.clock.advance(seconds: 31)
            #expect(await phone.cloud.favoriteIds == ["x"])
        }

        @Test func aFullServerIsLeftAloneUntilItAsks() async throws {
            let phone = try Phone()
            await phone.cloud.set(refuse: .json("{}", status: 503, headers: ["retry-after": "3600"]))
            #expect(await phone.engine.sync() == false)
            let count = phone.server.requests.count
            #expect(await phone.engine.sync(.foreground) == false)
            #expect(phone.server.requests.count == count)
            await phone.cloud.set(refuse: nil)
            await phone.clock.advance(seconds: 3_601)
            #expect(await phone.engine.sync(.foreground))
        }

        @Test func signingOutUploadsFirstThenClearsThePhone() async throws {
            let phone = try Phone()
            await phone.engine.sync()
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            _ = try await phone.database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "x", stopName: "X", timestamp: 5, eventId: "mine"))
            try await phone.engine.signOut()
            #expect(await phone.cloud.favoriteIds == ["x"])
            #expect(await phone.cloud.rideCount == 1)
            #expect(try await phone.favoriteIds == [])
            #expect(phone.account.user == nil)
        }

        @Test func aSyncCutOffBetweenPagesGoesOnAtTheNextLook() async throws {
            let phone = try Phone()
            for index in 0..<5 { await phone.cloud.seed(ride: "e\(index)") }
            let cloud = phone.cloud, server = phone.server
            server.handler = { request in
                if request.fields["reason"] as? String == "history-page" { throw URLError(.networkConnectionLost) }
                return await cloud.handle(request)
            }
            #expect(await phone.engine.sync() == false)
            #expect(try await phone.database.count(.boarded) == 2)
            server.handler = { await cloud.handle($0) }
            await phone.engine.syncOnForeground()
            #expect(try await phone.database.count(.boarded) == 5)
        }

        @Test func aFreshStartLooksSoonerThanAReturn() async throws {
            let phone = try Phone()
            await phone.engine.sync()
            let count = phone.server.requests.count
            await phone.clock.advance(seconds: 11 * 60)
            await phone.engine.syncOnForeground()
            #expect(phone.server.requests.count == count + 1)
            await phone.clock.advance(seconds: 11 * 60)
            await phone.engine.syncOnForeground()
            #expect(phone.server.requests.count == count + 1)
        }

        @Test(arguments: [true, false]) func anotherAccountsDataWaitsForAnAnswer(keep: Bool) async throws {
            let phone = try Phone()
            await phone.engine.sync()
            try await phone.database.addFavorite(makeStop("mine", 47.5, 19))
            // The same data and cursors under somebody else's sign-in, as after a restore.
            let secrets = MemoryStore()
            struct Saved: Encodable { var user: AccountUser; var refreshToken: String }
            secrets.setValue("account", Saved(user: AccountUser(uid: "u2"), refreshToken: "r"))
            let other = SyncEngine(
                database: phone.database, backend: BackendClient(config: testConfig, transport: phone.server, tokens: SignedIn()),
                account: Account(FirebaseAuth(config: testConfig.firebase, transport: phone.server, secrets: secrets), isAvailable: true),
                store: phone.store, clock: phone.clock.clock
            )
            await phone.cloud.seed(favorite: "theirs", name: "Övék")
            // Nothing of it goes anywhere before the rider has said what becomes of it.
            let count = phone.server.requests.count
            #expect(!(await other.sync()))
            other.schedulePush()
            await phone.clock.advance(seconds: 5)
            #expect(other.holdsOthersData)
            #expect(phone.server.requests.count == count)
            #expect(try await phone.favoriteIds == ["mine"])

            #expect(try await other.settleOthersData(keep: keep))
            #expect(!other.holdsOthersData)
            let sent = try #require(phone.server.requests.dropFirst(count).first).fields
            #expect(sent["replaceFavorites"] as? Bool == false)
            #expect(sent["tripHistoryAfterId"] as? Int == 0)
            #expect(try await phone.favoriteIds == (keep ? ["mine", "theirs"] : ["theirs"]))
            #expect(await phone.cloud.favoriteIds.contains("theirs"))
            await phone.clock.advance(seconds: 5)
            #expect(await phone.cloud.favoriteIds.contains("mine") == keep)
            // Settled for good.
            #expect(await other.sync())
        }

        /// They were in the old account already, so nothing said that they still had to go into the new one.
        @Test func keptRoutinesAndRidesGoIntoTheNewAccountToo() async throws {
            let phone = try Phone(), cloud = Cloud()
            let start = PresetStopRef(stopId: "a", name: "A", lat: 47.5, lon: 19)
            let ride = PresetLeg(id: "l", boardStop: start, alightStop: start, allowedRoutes: [.init(shortName: "7E", routeId: "r")])
            for id in ["work", "gone"] { try await phone.database.save(CommutePreset(id: id, name: id, startStop: start, legs: [ride])) }
            for id in ["mine", "removed"] { try await phone.database.addFavorite(makeStop(id, 47.5, 19)) }
            try await phone.database.addHistory(TripHistoryRow(type: "BOARDED", stopId: "S", stopName: "Kör", timestamp: 1, eventId: "e1"))
            #expect(await phone.engine.sync())
            try await phone.database.deletePreset("gone")
            #expect(await phone.engine.sync())
            try await phone.database.removeFavorite("removed")
            #expect(try await phone.database.pendingPresets().isEmpty)
            #expect(try await phone.database.pendingHistoryCount == 0)

            let secrets = MemoryStore()
            struct Saved: Encodable { var user: AccountUser; var refreshToken: String }
            secrets.setValue("account", Saved(user: AccountUser(uid: "u2"), refreshToken: "r"))
            let server = FakeServer { await cloud.handle($0) }
            let other = SyncEngine(
                database: phone.database, backend: BackendClient(config: testConfig, transport: server, tokens: SignedIn()),
                account: Account(FirebaseAuth(config: testConfig.firebase, transport: server, secrets: secrets), isAvailable: true),
                store: phone.store, clock: phone.clock.clock
            )
            await cloud.seed(favorite: "removed", name: "Övék")
            #expect(!(await other.sync()))
            #expect(try await other.settleOthersData(keep: true))
            #expect(await cloud.presetIds == ["work"])
            #expect(await cloud.rideCount == 1)
            #expect(await other.sync())
            #expect(await cloud.favoriteIds == ["mine", "removed"])
            #expect(try await phone.database.pendingPresets().isEmpty)
            #expect(try await phone.database.pendingHistoryCount == 0)
        }

        @Test func deletingTheAccountRemovesTheSignInToo() async throws {
            let phone = try Phone()
            var cleared = false
            phone.engine.onClear = { cleared = true }
            phone.server.handler = { request in
                if request.path.contains("/token") { return .json(#"{"id_token":"t","refresh_token":"r2","expires_in":"3600"}"#) }
                return .json(#"{"success":true}"#)
            }
            #expect(try await phone.engine.deleteAccount())
            let last = try #require(phone.server.requests.last)
            #expect(last.path.contains("accounts:delete"))
            #expect(last.fields["idToken"] as? String == "t")
            #expect(phone.account.user == nil)
            #expect(cleared)
        }

        @Test func anOldSignInCannotBeDeletedAndTheRiderIsTold() async throws {
            let phone = try Phone()
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            phone.server.handler = { request in
                if request.path.contains("/token") { return .json(#"{"id_token":"t","refresh_token":"r2","expires_in":"3600"}"#) }
                if request.path.contains("accounts:delete") { return .json(#"{"error":{"message":"CREDENTIAL_TOO_OLD_LOGIN_AGAIN"}}"#, status: 400) }
                return .json(#"{"success":true}"#)
            }
            #expect(try await phone.engine.deleteAccount() == false)
            #expect(try await phone.favoriteIds == [])
            #expect(phone.account.user == nil)
        }

        @Test func aFailedAccountDeletionKeepsThePhoneAsItIs() async throws {
            let phone = try Phone()
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            phone.server.handler = { _ in .json("{}", status: 500) }
            await #expect(throws: (any Error).self) { try await phone.engine.deleteAccount() }
            #expect(try await phone.favoriteIds == ["x"])
            #expect(phone.account.isSignedIn)
        }

        @Test func aTooLongNameDoesNotBlockTheSync() {
            let long = SyncFavorite(FavoriteRow(stopId: "a", stopName: "A", customName: String(repeating: "🚌", count: 60), addedAt: 1, sortOrder: 0))
            #expect(long.customName?.utf16.count == 80)
            #expect(SyncFavorite(FavoriteRow(stopId: "a", stopName: "A", customName: "Suli", addedAt: 1, sortOrder: 0)).customName == "Suli")
        }

        @Test func signingOutOfflineKeepsEverything() async throws {
            let phone = try Phone()
            try await phone.database.addFavorite(makeStop("x", 47.5, 19))
            phone.server.handler = { _ in throw URLError(.notConnectedToInternet) }
            await #expect(throws: (any Error).self) { try await phone.engine.signOut() }
            #expect(try await phone.favoriteIds == ["x"])
            #expect(phone.account.isSignedIn)
            try await phone.engine.signOut(force: true)
            #expect(try await phone.favoriteIds == [])
        }
    }
}

@Suite struct FirebaseAuthTests {
    private let answers: FakeServer.Handler = { request in
        if request.path == "/token" { return .json(#"{"id_token":"google"}"#) }
        if request.path.contains("signInWithIdp") {
            return .json(#"{"localId":"u1","idToken":"t1","refreshToken":"r1","expiresIn":"3600","email":"a@b.hu","displayName":"Teszt Elek"}"#)
        }
        return .json(#"{"id_token":"t2","refresh_token":"r2","expires_in":"3600"}"#)
    }

    @Test func signsInWithTheCodeAndRefreshesOnlyWhenNeeded() async throws {
        let server = FakeServer(answers), secrets = MemoryStore()
        let auth = FirebaseAuth(config: testConfig.firebase, transport: server, secrets: secrets)
        let user = try await auth.signIn(code: "c+1", verifier: "v")
        #expect(user.name == "Teszt Elek")
        let exchange = String(decoding: server.requests[0].body, as: UTF8.self)
        #expect(exchange.contains("code=c%2B1") && exchange.contains("code_verifier=v"))
        #expect(server.requests.allSatisfy { $0.headers["x-ios-bundle-identifier"] == "com.example.app" })
        #expect(try await auth.idToken(forceRefresh: false) == "t1")
        #expect(try await auth.idToken(forceRefresh: true) == "t2")
        // Another start of the app finds the account.
        let later = FirebaseAuth(config: testConfig.firebase, transport: server, secrets: secrets)
        #expect(later.initialUser == user)
        #expect(try await later.idToken(forceRefresh: false) == "t2")
    }

    @Test func manyCallersShareOneRefresh() async throws {
        let answers = answers
        let server = FakeServer { request in
            try await Task.sleep(for: .milliseconds(20))
            return try await answers(request)
        }
        let auth = FirebaseAuth(config: testConfig.firebase, transport: server, secrets: MemoryStore())
        _ = try await auth.signIn(googleIdToken: "g")
        let before = server.requests.count
        async let a = auth.idToken(forceRefresh: true)
        async let b = auth.idToken(forceRefresh: true)
        _ = try await (a, b)
        #expect(server.requests.count == before + 1)
    }

    @MainActor @Test func aRevokedSignInAsksForANewOne() async throws {
        let answers = answers
        let server = FakeServer(answers)
        let auth = FirebaseAuth(config: testConfig.firebase, transport: server, secrets: MemoryStore())
        _ = try await auth.signIn(googleIdToken: "g")
        let account = Account(auth, isAvailable: true)
        server.handler = { _ in .json("{}", status: 400) }
        await #expect(throws: (any Error).self) { try await auth.idToken(forceRefresh: true) }
        await account.checkSession()
        #expect(account.needsSignIn)
        server.handler = answers
        try await account.signIn(code: "c", verifier: "v")
        await account.checkSession()
        #expect(!account.needsSignIn)
    }

    /// What is on the phone belongs to the first account.
    @Test func signingInAgainWithAnotherAccountIsRefused() async throws {
        let answers = answers
        let server = FakeServer(answers)
        let auth = FirebaseAuth(config: testConfig.firebase, transport: server, secrets: MemoryStore())
        _ = try await auth.signIn(googleIdToken: "g")
        server.handler = { request in
            guard request.path.contains("signInWithIdp") else { return try await answers(request) }
            return .json(#"{"localId":"u2","idToken":"t9","refreshToken":"r9","expiresIn":"3600"}"#)
        }
        await #expect(throws: APIError.self) { try await auth.signIn(googleIdToken: "g") }
        #expect(try await auth.idToken(forceRefresh: false) == "t1")
        await auth.signOut()
        #expect(try await auth.signIn(googleIdToken: "g").uid == "u2")
    }

    @Test func signedOutHasNoToken() async throws {
        let auth = FirebaseAuth(config: testConfig.firebase, transport: FakeServer(answers), secrets: MemoryStore())
        _ = try await auth.signIn(googleIdToken: "g")
        await auth.signOut()
        #expect(try await auth.idToken(forceRefresh: false) == nil)
    }
}
