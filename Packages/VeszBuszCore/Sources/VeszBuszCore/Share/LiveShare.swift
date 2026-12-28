import Foundation
import Observation

/// Shares the running ride or routine as a link anyone can follow, and keeps
/// the server up to date until it ends.
@MainActor @Observable
public final class LiveShare {
    public enum State: Hashable { case idle, starting, active(url: String) }

    public private(set) var state = State.idle
    /// Friends the running share was sent to.
    public private(set) var sharedWith: Set<String> = []
    public private(set) var group: GroupSession?
    /// Everyone in the group, as the server sees them.
    public private(set) var groupView: PublicGroupView?
    /// An invite waiting for an answer.
    public var pendingInvite: GroupInvite?

    public var token: String? { session?.token }
    public var isActive: Bool { session != nil }

    private var session: ShareSession?
    @ObservationIgnored private let client: ShareClient
    @ObservationIgnored private let tracker: RideTracker
    @ObservationIgnored private let routine: RoutineTracker
    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let clock: TrackerClock

    @ObservationIgnored private var lastSnapshot: ShareSnapshot?
    @ObservationIgnored private var lastPushKey: String?
    @ObservationIgnored private var lastPushMs = 0
    @ObservationIgnored private var followsRoutine = false
    @ObservationIgnored private var pushing = false
    @ObservationIgnored private var pushAgain = false
    @ObservationIgnored private var groupWatch: Task<Void, Never>?
    @ObservationIgnored private var ending: Task<Void, Never>?
    /// The name given for the group, also sent with its invites.
    @ObservationIgnored private var myName = ""

    private struct PendingEnd: Codable {
        var token: String
        var ownerKey: String
        var request: ShareClient.EndRequest
    }

    private static let sessionKey = "live_share"
    private static let endsKey = "live_share_ends"
    private static let minPushMs = 5_000

    public init(client: ShareClient, tracker: RideTracker, routine: RoutineTracker, store: any KeyValueStore, clock: TrackerClock = .system) {
        self.client = client
        self.tracker = tracker
        self.routine = routine
        self.store = store
        self.clock = clock
        tracker.onChange { [weak self] in self?.changed() }
        routine.onChange { [weak self] in self?.changed() }
    }

    static func move(from old: any KeyValueStore, to new: any KeyValueStore) {
        for key in [sessionKey, endsKey] {
            guard let data = old.data(key) else { continue }
            new.set(key, data)
            old.set(key, nil)
        }
    }

    // MARK: Starting and stopping

    private var canShare: Bool {
        if let routine = routine.state {
            if case .arrived = routine.phase { return false }
            return true
        }
        return tracker.isActive
    }

    /// The link to send, of the running share if there is one.
    @discardableResult
    public func start() async throws -> String {
        if let session { return session.url }
        guard canShare else { throw APIError.rejected("Most nincs mit megosztani: indíts el egy követést.") }
        guard state != .starting else { throw APIError.rejected("A megosztás már indul.") }
        // Built without our server's key: it would only answer 403.
        guard !client.config.clientKey.isEmpty else { throw APIError.rejected("Ebből a változatból nem lehet élő megosztást indítani.") }
        state = .starting
        do {
            let created = try await client.create(routine: routine.isActive)
            guard canShare else {
                queueEnd(PendingEnd(token: created.token, ownerKey: created.ownerKey, request: .init(reason: "stopped")))
                throw APIError.rejected("A követés közben véget ért.")
            }
            store.setValue(Self.sessionKey, created)
            session = created
            state = .active(url: created.url)
            followsRoutine = routine.isActive
            lastPushKey = nil
            changed()
            return created.url
        } catch {
            state = .idle
            throw error
        }
    }

    public func stop() { finish("stopped") }

    /// At launch, on return and with the network back: a share that could not be ended is ended now.
    public func endLeftovers() {
        if let stale: ShareSession = store.value(Self.sessionKey), session == nil {
            store.set(Self.sessionKey, nil)
            queueEnd(PendingEnd(token: stale.token, ownerKey: stale.ownerKey, request: .init(reason: "stopped")))
        } else {
            // Not at the end of a wait of many minutes.
            ending?.cancel()
            ending = nil
            sendEnds()
        }
    }

    /// `reason` is nil when the server has already ended it.
    private func finish(_ reason: String?, _ snapshot: ShareSnapshot? = nil) {
        guard let current = session else { return }
        session = nil
        store.set(Self.sessionKey, nil)
        lastSnapshot = nil
        sharedWith = []
        clearGroup()
        state = .idle
        if let reason {
            queueEnd(PendingEnd(token: current.token, ownerKey: current.ownerKey, request: .init(reason: reason, snapshot: snapshot)))
        }
    }

    // MARK: Ending on the server

    /// Kept until the server confirms, or a link would stay live for hours.
    private var pendingEnds: [PendingEnd] {
        get { store.value(Self.endsKey) ?? [] }
        set { store.setValue(Self.endsKey, newValue.isEmpty ? nil : newValue) }
    }

    private func queueEnd(_ end: PendingEnd) {
        pendingEnds.append(end)
        ending?.cancel()
        ending = nil
        sendEnds()
    }

    private func sendEnds() {
        guard ending == nil, !pendingEnds.isEmpty else { return }
        ending = Task { [weak self, client, clock] in
            for wait in [0, 5_000, 15_000, 60_000, 300_000, 900_000] {
                if wait > 0, (try? await clock.sleep(wait)) == nil { return }
                guard let ends = self?.pendingEnds else { return }
                for end in ends {
                    guard let status = try? await client.end(end.token, ownerKey: end.ownerKey, end.request), !Task.isCancelled else { continue }
                    var retry = status == 408 || status == 429 || status >= 500
                    if status == 400, end.request.snapshot != nil {
                        // The final snapshot was refused: end the link without it.
                        let bare = ShareClient.EndRequest(reason: end.request.reason)
                        retry = ((try? await client.end(end.token, ownerKey: end.ownerKey, bare)) ?? 500) >= 500
                    }
                    if !retry { self?.pendingEnds.removeAll { $0.token == end.token } }
                }
                if self?.pendingEnds.isEmpty ?? true { break }
            }
            if !Task.isCancelled { self?.ending = nil }
        }
    }

    // MARK: Keeping the server up to date

    /// Handled a moment later: a ride may be changing hands right now.
    private func changed() {
        guard session != nil else { return }
        pushAgain = true
        guard !pushing else { return }
        pushing = true
        Task {
            while pushAgain {
                pushAgain = false
                await push()
            }
            pushing = false
        }
    }

    private func push() async {
        guard session != nil else { return }
        let now = clock.now()
        if let routine = routine.state {
            followsRoutine = true
            if case .arrived = routine.phase {
                return finish("arrived", RoutineShareSnapshotBuilder.build(routine, ridingJourney: nil, boardingStopIndex: 0, now: now))
            }
            var riding: OnboardJourney?
            var phase = "waiting"
            if case .riding(let ride) = routine.phase {
                phase = "riding"
                riding = tracker.journey.flatMap { $0.tripId == ride.tripId ? $0 : nil }
            }
            let key = [
                phase, "\(routine.ridden.count)", "\(riding?.currentStopIndex ?? -1)", "\(riding?.isUnderway ?? false)", routine.evaluation?.best?.id ?? "",
            ].joined(separator: ":")
            if let snapshot = RoutineShareSnapshotBuilder.build(
                routine, ridingJourney: riding, boardingStopIndex: tracker.boardIndex, now: now
            ) {
                await send(key, snapshot)
            }
            return
        }
        if routine.isTransitioning { return }
        if followsRoutine {
            // The rider followed another vehicle: the same link goes on with it.
            guard routine.lastEnd == .handedOver else { return finish(routine.lastEnd == .arrived ? "arrived" : "stopped") }
            followsRoutine = false
        }
        if var arrived = tracker.arrived {
            arrived.currentStopIndex = arrived.destinationStopIndex ?? arrived.currentStopIndex
            return finish("arrived", ShareSnapshotBuilder.single(arrived, boardingStopIndex: tracker.boardIndex, now: now, phase: "arrived"))
        }
        guard let journey = tracker.journey else { return finish("stopped") }
        let key = "\(journey.tripId):\(journey.currentStopIndex):\(journey.isUnderway):\(journey.destinationStopIndex ?? -1)"
        if let snapshot = ShareSnapshotBuilder.single(journey, boardingStopIndex: tracker.boardIndex, now: now) { await send(key, snapshot) }
    }

    /// News goes out at once, anything else at most every few seconds.
    private func send(_ key: String, _ snapshot: ShareSnapshot) async {
        lastSnapshot = snapshot
        guard let current = session, key != lastPushKey || clock.nowMs - lastPushMs >= Self.minPushMs else { return }
        let sentMs = clock.nowMs
        guard let status = try? await client.update(current, snapshot), session == current else { return }
        if (200..<300).contains(status) {
            lastPushKey = key
            lastPushMs = sentMs
        } else if status == 404 || status == 410 {
            finish(nil) // Expired or ended on the server.
        }
    }

    // MARK: Friends

    public var handoff: ShareHandoff? { session.map { ShareHandoff(token: $0.token, snapshot: lastSnapshot) } }

    public func markShared(with uids: [String], token: String) {
        if session?.token == token { sharedWith.formUnion(uids) }
    }

    // MARK: Group trips

    public func startGroup(name: String) async throws -> GroupSession {
        if let group { return group }
        try await start()
        guard let current = session else { throw APIError.rejected("A megosztás közben véget ért.") }
        let created = try await client.createGroup(current, name: name.trimmed)
        try setGroup(created, of: current)
        myName = name.trimmed
        return created
    }

    public func join(_ invite: GroupInvite, name: String) async throws {
        if group?.token == invite.groupToken {
            pendingInvite = nil
            return
        }
        let wasSharing = isActive
        try await start()
        guard let current = session else { throw APIError.rejected("A megosztás közben véget ért.") }
        let joined: GroupSession
        do {
            joined = try await client.joinGroup(invite.groupToken, joinKey: invite.joinKey, current, name: name.trimmed)
        } catch {
            // Started only to join: nobody has this link.
            if !wasSharing, session == current { stop() }
            switch error as? APIError {
            case .http(409): throw APIError.rejected("A közös út megtelt, már nem lehet csatlakozni.")
            case .http(403), .http(404), .http(410):
                pendingInvite = nil
                throw APIError.rejected("Ez a közös út már véget ért.")
            default: throw error
            }
        }
        try setGroup(joined, of: current)
        myName = name.trimmed
        pendingInvite = nil
    }

    public func offer(_ invite: GroupInvite) {
        if group?.token != invite.groupToken { pendingInvite = invite }
    }

    /// What to send to someone so they can join.
    public var groupInvite: GroupInvite? {
        guard let group else { return nil }
        let trip = handoff
        return GroupInvite(groupToken: group.token, joinKey: group.joinKey, fromName: myName, route: trip?.route, final: trip?.final)
    }

    public func leaveGroup() async throws {
        guard let group else { return }
        if let current = session {
            guard Self.hasLeft(try await client.leaveGroup(group.token, current)) else { throw APIError.rejected("Nem sikerült kilépni, próbáld újra.") }
        }
        if self.group?.token == group.token { clearGroup() }
    }

    /// 404 and 410: the share or the group is gone, so nobody shows it any more.
    private static func hasLeft(_ status: Int) -> Bool { (200..<300).contains(status) || status == 404 || status == 410 }

    private func setGroup(_ next: GroupSession, of current: ShareSession) throws {
        guard session == current else { throw APIError.rejected("A megosztás közben véget ért.") }
        let replaced = group
        if replaced?.token != next.token { groupView = nil }
        group = next
        groupWatch?.cancel()
        groupWatch = Task { [weak self, client] in
            for await event in client.watchGroup(next.token) {
                guard let self, self.group?.token == next.token else { return }
                if case .update(let view, _) = event { self.groupView = view }
            }
        }
        // The server keeps a share in every group it joined: leave the old one.
        guard let replaced, replaced.token != next.token else { return }
        Task { [weak self, client, clock] in
            for wait in [0, 5_000, 15_000, 30_000, 60_000, 60_000, 60_000] {
                if wait > 0, (try? await clock.sleep(wait)) == nil { return }
                guard self?.session == current, self?.group?.token != replaced.token else { return }
                if let status = try? await client.leaveGroup(replaced.token, current), status != 408, status != 429, status < 500 { return }
            }
        }
    }

    private func clearGroup() {
        groupWatch?.cancel()
        groupWatch = nil
        group = nil
        groupView = nil
        myName = ""
    }
}
