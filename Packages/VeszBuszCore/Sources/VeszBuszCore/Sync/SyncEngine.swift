import Foundation
import Observation

/// Keeps favourites, routines, recent stops and the ride log the same on every
/// phone of the account. The phone's own database is what the app shows; a
/// failed sync changes nothing in it.
@MainActor @Observable
public final class SyncEngine {
    public enum Reason: String {
        case full, signout, mutation, foreground
        case nextPage = "history-page"
    }

    /// How far this phone has read the server's changes.
    private struct Cursors: Codable {
        var historyId = 0
        var historyRevision = 0
        var presetsTimestamp = 0
        var presetsId = ""
        var presetsRevision = 0
        var recents: Int?
        var retryAfterMs = 0
        var lastFullMs = 0
        /// An edit that has not reached the server yet.
        var needsPush = false
        /// The routines were just asked for from the beginning, because of a newer edit this phone had let pass.
        var hasStartedOver: Bool?
        /// The account is being deleted, and the server has not said yet that it is gone.
        var isDeleting: Bool?
        /// Whose changes these are. After a restore from a backup another
        /// account may sign in.
        var uid: String?
    }

    private struct Failure: Error {
        var message: String
        /// Network trouble or a busy server: worth trying again.
        var transient: Bool
    }

    public private(set) var isSyncing = false
    public private(set) var lastError: String?
    public private(set) var lastSync: Date?
    /// What is on this phone belongs to another account than the one signed in, as after a restore from a backup.
    /// Nothing goes up or comes down until the rider has said what becomes of it.
    public private(set) var holdsOthersData = false

    @ObservationIgnored private let database: Database
    @ObservationIgnored private let backend: BackendClient
    @ObservationIgnored private let account: Account
    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let clock: TrackerClock
    @ObservationIgnored private let exclusive = Exclusive()
    @ObservationIgnored private var push: Task<Void, Never>?
    /// Runs when the account's data leaves the phone.
    @ObservationIgnored var onClear: (() -> Void)?
    @ObservationIgnored private var hasAsked = false
    @ObservationIgnored private var cursors: Cursors { didSet { store.setValue(Self.key, cursors) } }

    private static let key = "sync_cursors"
    private static let historyPage = 250
    private static let recentsPage = 10
    private static let timeout: TimeInterval = 35
    private static let foregroundIntervalMs = 6 * 3_600_000
    /// A fresh start looks sooner: the rider may come from another phone.
    private static let startIntervalMs = 10 * 60_000
    private static let maxPages = 40
    private static let quickPages = 7

    public init(database: Database, backend: BackendClient, account: Account, store: any KeyValueStore, clock: TrackerClock = .system) {
        self.database = database
        self.backend = backend
        self.account = account
        self.store = store
        self.clock = clock
        cursors = store.value(Self.key) ?? Cursors()
        if cursors.lastFullMs > 0 { lastSync = Date(epochMs: cursors.lastFullMs) }
    }

    /// The next sync starts from the beginning.
    static func forget(in store: any KeyValueStore) { store.set(key, nil) }

    // MARK: Entry points

    /// Everything, page by page. Returns whether it went through.
    @discardableResult
    public func sync(_ reason: Reason = .full) async -> Bool {
        guard account.isSignedIn else { return false }
        isSyncing = true
        defer { isSyncing = false }
        var next = reason
        var issues: [String] = []
        pages: for page in 0..<Self.maxPages {
            // The server takes ten requests a minute; a log of years needs more pages than that.
            if page >= Self.quickPages, (try? await clock.sleep(6_500)) == nil { return false }
            switch await exclusive.run({ [self, next] in await syncPage(next) }) {
            case .failure(let failure):
                lastError = failure.message
                await account.checkSession()
                return false
            case .success(let page):
                issues = page.issues
                lastSync = clock.now()
                if !page.more { break pages }
                next = .nextPage
            }
        }
        lastError = Self.problem(issues)
        return issues.isEmpty
    }

    private static func problem(_ routines: [String]) -> String? {
        switch routines.count {
        case 0: nil
        case 1: "Ez a rutin nem került fel a szerverre: „\(routines[0])”. A telefonon megvan."
        default: "\(routines.count) rutin nem került fel a szerverre. A telefonon megvannak."
        }
    }

    public func syncOnForeground() async {
        guard account.isSignedIn else { return }
        // Cut off in the middle: the rider has asked for it, so it is seen through.
        if cursors.isDeleting == true {
            _ = try? await deleteAccount()
            return
        }
        let interval = hasAsked ? Self.foregroundIntervalMs : Self.startIntervalMs
        hasAsked = true
        if clock.nowMs - cursors.lastFullMs >= interval {
            await sync(.foreground)
        } else if cursors.needsPush {
            schedulePush()
        }
    }

    /// After a favourite or routine changed. Quick edits go out together.
    public func schedulePush() {
        guard account.isSignedIn else { return }
        cursors.needsPush = true
        push?.cancel()
        push = Task { [weak self, clock] in
            for wait in [1_000, 30_000, 120_000, 600_000] {
                guard (try? await clock.sleep(wait)) != nil, let self else { return }
                guard case .failure(let failure) = await self.exclusive.run({ await self.pushEdits() }), failure.transient else { return }
            }
        }
    }

    /// Uploads what is only here, then clears the phone. Throws when something
    /// could not be uploaded; `force` drops it.
    public func signOut(force: Bool = false) async throws {
        push?.cancel()
        if force {
            _ = try await alone { [self] in try await clear() }
            return
        }
        for _ in 0..<6 {
            guard await sync(.signout) else { throw APIError.rejected(lastError ?? "Nem sikerült feltölteni az adatokat.") }
            guard try await database.pendingHistoryCount == 0, try await database.pendingPresets().isEmpty else { continue }
            if case .failure(let failure) = await exclusive.run({ [self] in await pushEdits() }) {
                throw APIError.rejected(failure.message)
            }
            // What was saved meanwhile goes up first.
            if try await alone({ [self] in try await clear(onlyUploaded: true) }) { return }
        }
        throw APIError.rejected("Még tart az adatok feltöltése, próbáld újra egy kicsit később.")
    }

    /// The server deletes first; nothing may be uploaded after that. Returns
    /// whether the sign-in itself is gone too.
    @discardableResult
    public func deleteAccount() async throws -> Bool {
        push?.cancel()
        return try await alone { [self] in
            // Asked for before, and never settled.
            let wasOpen = cursors.isDeleting == true
            cursors.isDeleting = true
            do { try await backend.deleteAccount() } catch {
                // Without an answer it may be gone all the same. Then it is asked again, and nothing goes up until that is settled.
                let isOpen = [.timedOut, .networkConnectionLost, .badServerResponse].contains((error as? URLError)?.code)
                    // No network, or a server in trouble, is no answer to that first time either.
                    || (wasOpen && caught(error).transient)
                guard isOpen else {
                    cursors.isDeleting = nil
                    throw error
                }
                throw APIError.rejected("Megszakadt a kapcsolat a törlés közben. Az app következő megnyitásakor folytatódik.")
            }
            let isGone = await account.deleteIdentity()
            _ = try await clear()
            return isGone
        }
    }

    /// The rider's answer to `holdsOthersData`: the data becomes theirs, or it leaves the phone. Then the account is synced.
    @discardableResult
    public func settleOthersData(keep: Bool) async throws -> Bool {
        push?.cancel()
        try await alone { [self] in
            guard holdsOthersData, let uid = account.user?.uid else { return }
            // Another account's position would read as "I removed all these".
            if keep { try await database.forgetFavoritesCursor() } else {
                try await database.clearPersonalData()
                onClear?()
            }
            cursors = Cursors()
            cursors.uid = uid
            lastSync = nil
            holdsOthersData = false
        }
        return await sync()
    }

    private func alone<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await exclusive.run { () -> Result<T, any Error> in
            do { return .success(try await work()) } catch { return .failure(error) }
        }.get()
    }

    /// False when something is still to be sent, and `onlyUploaded` asked to look.
    private func clear(onlyUploaded: Bool = false) async throws -> Bool {
        if onlyUploaded, cursors.needsPush { return false }
        do {
            guard try await database.clearPersonalData(onlyUploaded: onlyUploaded) else { return false }
        } catch {
            throw APIError.rejected("Nem sikerült törölni az adatokat a telefonról.")
        }
        cursors = Cursors()
        lastSync = nil
        lastError = nil
        holdsOthersData = false
        await account.signOut()
        onClear?()
        return true
    }

    // MARK: Requests

    /// The favourites as read before a request. Without a cursor this phone
    /// has not seen the server's list, so it must not replace it.
    private struct Favorites {
        var rows: [FavoriteRow]
        var cursor: Int?
        var live: [SyncFavorite] { rows.filter { !$0.pendingRemoval }.map(SyncFavorite.init) }
        var replaces: Bool { cursor != nil && !rows.isEmpty }
    }

    private func readFavorites() async throws -> Favorites {
        Favorites(rows: try await database.favoritesForSync().filter(\.isSendable), cursor: try await database.favoritesCursor)
    }

    private func request(_ reason: Reason, _ favorites: Favorites, _ presets: [PresetRow]) -> SyncRequest {
        SyncRequest(
            email: account.user?.email, display_name: account.user?.name, replaceFavorites: favorites.replaces,
            lastSyncAt: favorites.cursor, reason: reason.rawValue, presets: presets.isEmpty ? nil : presets.map(SyncPreset.init),
            presetsSince: cursors.presetsTimestamp > 0 ? cursors.presetsTimestamp : nil, presetsSinceId: cursors.presetsId,
            presetsAfterRevision: cursors.presetsRevision
        )
    }

    private func send(_ request: SyncRequest) async throws -> SyncResponse {
        let result = try await backend.send("user/sync", method: "POST", body: request, authenticated: true, timeout: Self.timeout)
        let answer = try? JSONDecoder().decode(SyncResponse.self, from: result.data)
        if result.isSuccess, let answer, answer.success == true {
            if cursors.retryAfterMs != 0 { cursors.retryAfterMs = 0 }
            return answer
        }
        if result.status == 503, let seconds = result.headers["retry-after"].flatMap(Int.init) {
            cursors.retryAfterMs = clock.nowMs + seconds.clamped(to: 1...86_400) * 1000
        }
        throw Failure(
            message: answer?.error?.nonBlank ?? APIError.http(result.status).userMessage,
            transient: result.status == 408 || result.status == 429 || result.status >= 500
        )
    }

    private func caught(_ error: any Error) -> Failure {
        if let failure = error as? Failure { return failure }
        // The sign-in server's bad moment passes as well.
        let passes = if case .http(let status) = error as? APIError { status == 408 || status == 429 || status >= 500 } else { error is URLError }
        return Failure(message: error.userMessage, transient: passes)
    }

    /// The server's daily budget is used up; it said when to come back.
    private var isPaused: Bool { clock.nowMs < cursors.retryAfterMs }
    private static let paused = Failure(message: "A szerver mára betelt, holnap folytatódik a szinkronizálás.", transient: true)

    /// The signed-in account, with the cursors made ready for it.
    private func owner() async throws -> String {
        guard let uid = account.user?.uid else { throw APIError.notSignedIn }
        guard cursors.isDeleting != true else { throw APIError.rejected("A fiók törlése még folyamatban van.") }
        if let known = cursors.uid, known != uid {
            holdsOthersData = true
            throw APIError.rejected("Ezen a telefonon egy másik fiók adatai vannak.")
        }
        if cursors.uid != uid { cursors.uid = uid }
        return uid
    }

    private struct Page {
        /// There is more to fetch or send.
        var more: Bool
        /// Routines the server would not take, by name.
        var issues: [String]
    }

    private func syncPage(_ reason: Reason) async -> Result<Page, Failure> {
        if isPaused, reason != .full, reason != .signout { return .failure(Self.paused) }
        do {
            let uid = try await owner()
            let favorites = try await readFavorites()
            let rides = try await database.historyForSync(limit: Self.historyPage)
            let recents = try await database.recents(limit: Self.recentsPage).map { SyncRecent($0.stop, searchedAt: $0.searchedAt) }
            let presets = try await database.pendingPresets(), moved = try await database.movedPresetIds()
            var request = request(reason, favorites, presets)
            request.favorites = favorites.replaces ? favorites.live : nil
            request.tripHistory = rides.isEmpty ? nil : rides.map(SyncRide.init)
            request.tripHistoryAfterId = cursors.historyId
            request.tripHistoryAfterChangeRevision = cursors.historyRevision
            request.recentSearches = recents
            request.replaceRecentSearches = cursors.recents != nil
            request.recentSearchesLastSyncAt = cursors.recents

            let answer = try await send(request)
            guard account.user?.uid == uid else { return .failure(caught(APIError.notSignedIn)) }
            let removalsWait = try await merge(answer, favorites)
            let remoteRides = [answer.tripHistory, answer.tripHistoryRecent, answer.tripHistoryChanged].flatMap { $0?.values ?? [] }
            try await database.mergeHistory(remoteRides.map(\.row), sent: rides)

            // A stop searched during the request wins over the server's list.
            let now = try await database.recents(limit: Self.recentsPage).map { SyncRecent($0.stop, searchedAt: $0.searchedAt) }
            let recentsChanged = now != recents
            let merged = answer.recentSearches?.values ?? []
            if !recentsChanged, !merged.isEmpty || recents.isEmpty {
                try await database.replaceRecents(merged.map { ($0.stop, $0.searchedAt) })
            }
            let (issues, asksAgain) = try await merge(answer, sent: presets, moved: moved)

            // Only after everything is stored: a lost page would never come back.
            var cursors = cursors
            cursors.historyId = answer.tripHistoryNextId ?? cursors.historyId
            cursors.historyRevision = answer.tripHistoryNextChangeRevision ?? cursors.historyRevision
            if !recentsChanged, let time = answer.serverTime { cursors.recents = time }
            let more = answer.tripHistoryHasMore == true || answer.tripHistoryChangesHasMore == true || answer.presetsTruncated == true
                || rides.count >= Self.historyPage || recentsChanged || removalsWait || asksAgain
            // Cut off between two pages, the next look goes on from here.
            if !more { cursors.lastFullMs = clock.nowMs }
            self.cursors = cursors

            sendRest(favorites, answer)
            return .success(Page(more: more, issues: issues))
        } catch {
            await database.uploadEnded()
            return .failure(caught(error))
        }
    }

    /// The first sync could not send favourites only this phone has.
    private func sendRest(_ favorites: Favorites, _ answer: SyncResponse) {
        guard favorites.cursor == nil else { return }
        let known = Set((answer.favorites?.values ?? []).map(\.stopId))
        if favorites.live.contains(where: { !known.contains($0.stopId) }) { schedulePush() }
    }

    /// Favourites and routines only, right after an edit.
    private func pushEdits() async -> Result<Void, Failure> {
        if isPaused { return .failure(Self.paused) }
        do {
            let uid = try await owner()
            let favorites = try await readFavorites()
            let presets = try await database.pendingPresets(), moved = try await database.movedPresetIds()
            var request = request(.mutation, favorites, presets)
            // Without a look at the account's own list, ours would write over its names and its order.
            request.favorites = favorites.cursor == nil ? nil : favorites.live
            cursors.needsPush = false
            let answer = try await send(request)
            guard account.user?.uid == uid else { throw APIError.notSignedIn }
            let removalsWait = try await merge(answer, favorites)
            let (issues, asksAgain) = try await merge(answer, sent: presets, moved: moved)
            lastError = Self.problem(issues)
            // A refused routine stays pending: asking again would not help.
            let pending = try await database.pendingPresets(limit: 1)
            // Nor would it where the server says nothing of them at all.
            let morePresets = issues.isEmpty && !pending.isEmpty && answer.acceptedPresetIds?.isEmpty == false
            if removalsWait || asksAgain || morePresets || answer.presetsTruncated == true { schedulePush() }
            sendRest(favorites, answer)
            return .success(())
        } catch {
            let failure = caught(error)
            // Offline is nothing to tell, it goes up later.
            if failure.transient { cursors.needsPush = true } else { lastError = failure.message }
            await account.checkSession()
            return .failure(failure)
        }
    }

    private func merge(_ answer: SyncResponse, _ favorites: Favorites) async throws -> Bool {
        // Saying nothing about them is not the same as having none.
        guard let known = answer.knownFavorites else { return false }
        return try await database.mergeFavorites(
            known.map(\.row), sent: favorites.rows, replaced: favorites.replaces, serverTime: answer.serverTime
        )
    }

    /// Returns which routines the server would not take, and whether there is more to say or to hear about them.
    private func merge(_ answer: SyncResponse, sent: [PresetRow], moved: [String]) async throws -> (issues: [String], asksAgain: Bool) {
        let accepted = Set(answer.acceptedPresetIds ?? [])
        try await database.mergePresets((answer.presets?.values ?? []).map(\.row), accepted: sent.filter { accepted.contains($0.id) })
        var cursors = cursors
        cursors.presetsRevision = max(cursors.presetsRevision, answer.presetsNextRevision ?? 0)
        if let timestamp = answer.presetsCursor {
            let id = answer.presetsCursorId ?? ""
            if (timestamp, id) > (cursors.presetsTimestamp, cursors.presetsId) {
                cursors.presetsTimestamp = timestamp
                cursors.presetsId = id
            }
        }
        // With more pages to come, the latest version of one of them may still be missing.
        if !moved.isEmpty, answer.presetsTruncated != true { try await database.sendMoved(moved) }

        // Somebody else's edit is newer. It comes only once, and a phone that has let it pass has to ask from the beginning.
        var stuck: [PresetRow] = []
        for id in Set(answer.conflictedPresetIds ?? []) {
            if let row = try await database.presetRow(id), row.pendingSync, sent.contains(row) { stuck.append(row) }
        }
        let startsOver = !stuck.isEmpty && cursors.hasStartedOver != true
        cursors.hasStartedOver = stuck.isEmpty ? nil : true
        if startsOver { (cursors.presetsRevision, cursors.presetsTimestamp, cursors.presetsId) = (0, 0, "") }
        self.cursors = cursors

        let refused = Set((answer.rejectedPresetIds ?? []) + (startsOver ? [] : stuck.map(\.id)))
        return (sent.filter { refused.contains($0.id) }.map(\.name), startsOver || !moved.isEmpty)
    }
}
