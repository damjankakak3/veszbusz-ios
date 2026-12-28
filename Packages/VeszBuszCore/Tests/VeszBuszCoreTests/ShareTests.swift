import Foundation
import Testing
@testable import VeszBuszCore

@Suite struct SSEParserTests {
    @Test func readsEventsAcrossAnyChunks() {
        let text = ": ping\n\nevent: state\ndata: {\"a\":\ndata: 1}\n\ndata: plain\r\n\r\n"
        for size in [1, 3, 7, 200] {
            var parser = SSEParser()
            var events: [SSEParser.Event] = []
            let bytes = Array(text.utf8)
            for start in stride(from: 0, to: bytes.count, by: size) {
                events += parser.feed(Data(bytes[start..<min(start + size, bytes.count)]))
            }
            #expect(events == [.init(name: "state", data: "{\"a\":\n1}"), .init(name: "message", data: "plain")])
        }
    }
}

@Suite struct AppLinkTests {
    private let key = String(repeating: "k", count: 43)

    @Test func opensSharesAndGroupsFromBothForms() {
        #expect(AppLink(URL(string: "https://vezbusz.xtn.hu/s/AbCdEfGhIjKl")!) == .share(token: "AbCdEfGhIjKl"))
        #expect(AppLink(URL(string: "veszbusz://s/AbCdEfGhIjKl")!) == .share(token: "AbCdEfGhIjKl"))
        #expect(AppLink(URL(string: "veszbusz://vezbusz.xtn.hu/g/AbCdEfGhIjKl")!) == .group(token: "AbCdEfGhIjKl"))
        #expect(AppLink(pasted: "Nézd: https://veszbusz.xtn.hu/g/AbCdEfGhIjKl szia") == .group(token: "AbCdEfGhIjKl"))
    }

    @Test func refusesAnythingElse() {
        for bad in [
            "https://example.com/s/AbCdEfGhIjKl", "https://vezbusz.xtn.hu/s/short", "https://vezbusz.xtn.hu/x/AbCdEfGhIjKl",
            "https://vezbusz.xtn.hu/s/AbCdEfGhIjKl/more", "http://vezbusz.xtn.hu/s/AbCdEfGhIjKl", "veszbusz://join/AbCdEfGhIjKl?key=bad",
        ] { #expect(AppLink(URL(string: bad)!) == nil, "\(bad)") }
    }

    @Test func inviteSurvivesTheRoundTrip() {
        let invite = GroupInvite(groupToken: "AbCdEfGhIjKl", joinKey: key, fromName: "Árvíz Tűrő", route: "7E", final: "Telep & vidéke")
        #expect(AppLink(invite.url!) == .groupInvite(invite))
    }
}

@MainActor
private struct Sharing {
    let server = FakeServer()
    let tracker: RideTracker
    let share: LiveShare
    let store = MemoryStore()
    let clock = VirtualClock()
    let rides = FakeRides()

    init() throws {
        let platform = FakePlatform(), database = try Database(path: nil)
        tracker = RideTracker(rides: rides, database: database, platform: platform, clock: clock.clock)
        let routine = RoutineTracker(
            tracker: tracker, rides: rides, planner: NoPlans(), database: database, pins: PinnedRoutineStore(store: store),
            platform: platform, clock: clock.clock
        )
        share = LiveShare(
            client: ShareClient(config: testConfig, transport: server, streams: server, clock: clock.clock),
            tracker: tracker, routine: routine, store: store, clock: clock.clock
        )
        server.handler = { request in
            switch (request.method, request.path) {
            case ("POST", "/api/shares"): .json(#"{"token":"AbCdEfGhIjKl","ownerKey":"owner","url":"https://x/s/AbCdEfGhIjKl","silenceTtlSec":7200}"#)
            case ("POST", "/api/groups"): .json(#"{"token":"GrOuPtOkEn12","joinKey":"join","url":"https://x/g/GrOuPtOkEn12"}"#)
            default: .json("{}")
            }
        }
    }

    func sent(_ method: String, _ suffix: String) -> [FakeServer.Request] {
        server.requests.filter { $0.method == method && $0.path.hasSuffix(suffix) }
    }
}

private struct NoPlans: RoutinePlanning {
    func plan(_ preset: CommutePreset, now: Date, mode: RoutinePlanMode, incoming: TransferArrival?) async -> PresetEvaluation {
        PresetEvaluation(presetId: preset.id, evaluatedAt: now, startAt: now, branches: [], failures: [])
    }
}

/// Four stops, two minutes apart.
private func ride(from start: Date) -> OnboardJourney {
    makeJourney(
        "T1", route: TransitRoute(id: "BKK_0070", shortName: "7"),
        stops: (0..<4).map { (makeStop("S\($0)", 47.5, 19 + Double($0) * 0.01), Date(epoch: start.epochSeconds + $0 * 120)) },
        vehicle: TrackedVehicle(vehicleId: "V1", tripId: "T1", routeId: "BKK_0070", lat: 47.5, lon: 19, lastUpdate: start)
    )
}

extension TimedTests {
    @MainActor @Suite struct LiveShareTests {
        @Test func followsTheRideAndEndsWithIt() async throws {
            let phone = try Sharing()
            await #expect(throws: (any Error).self) { try await phone.share.start() }
            phone.tracker.start(ride(from: phone.clock.now))
            #expect(try await phone.share.start() == "https://x/s/AbCdEfGhIjKl")
            #expect(phone.server.requests[0].headers["x-veszbusz-key"] == "client")
            await phone.clock.settle()
            let state = try #require(phone.sent("PUT", "/state").first)
            #expect(state.headers["authorization"] == "Bearer owner")
            #expect(state.fields["phase"] as? String == "riding")
            phone.tracker.stop()
            await phone.clock.settle()
            #expect(phone.share.state == .idle)
            #expect(phone.sent("POST", "/end").first?.fields["reason"] as? String == "stopped")
        }

        @Test func theStopAheadIsSentWhileUnderWay() throws {
            var journey = ride(from: VirtualClock().now)
            func current() throws -> Int? {
                try #require(ShareSnapshotBuilder.single(journey, boardingStopIndex: 0, now: journey.stops[0].scheduledArrival)).legs[0].currentStopIndex
            }
            journey.vehicle.approachesStop = false
            let standing = try #require(try current())
            journey.vehicle.approachesStop = true
            #expect(try current() == standing + 1)
        }

        @Test func anEndIsRepeatedUntilTheServerTakesIt() async throws {
            let phone = try Sharing()
            phone.tracker.start(ride(from: phone.clock.now))
            try await phone.share.start()
            await phone.clock.settle()
            phone.server.handler = { _ in throw URLError(.notConnectedToInternet) }
            phone.share.stop()
            await phone.clock.settle()
            #expect(phone.share.state == .idle)
            phone.server.handler = { _ in .json("{}") }
            let before = phone.sent("POST", "/end").count
            await phone.clock.advance(seconds: 6)
            #expect(phone.sent("POST", "/end").count == before + 1)
            await phone.clock.advance(seconds: 3_600)
            #expect(phone.sent("POST", "/end").count == before + 1)
        }

        @Test func aShareGoneOnTheServerEndsHereWithoutARequest() async throws {
            let phone = try Sharing()
            phone.server.handler = { request in
                request.method == "PUT" ? .json("{}", status: 410)
                    : .json(#"{"token":"AbCdEfGhIjKl","ownerKey":"owner","url":"https://x/s/AbCdEfGhIjKl"}"#)
            }
            phone.tracker.start(ride(from: phone.clock.now))
            try await phone.share.start()
            await phone.clock.settle()
            #expect(phone.share.state == .idle)
            #expect(phone.sent("POST", "/end").isEmpty)
        }

        @Test func aShareLeftByAnEarlierRunIsEnded() async throws {
            let phone = try Sharing()
            phone.store.setValue("live_share", ShareSession(token: "OldToken1234", ownerKey: "old", url: ""))
            phone.share.endLeftovers()
            await phone.clock.settle()
            #expect(phone.server.requests.map(\.path) == ["/api/shares/OldToken1234/end"])
            #expect(phone.server.requests[0].headers["authorization"] == "Bearer old")
        }

        @Test func groupStartsWithTheShareAndFriendsAreMarkedForItOnly() async throws {
            let phone = try Sharing()
            phone.tracker.start(ride(from: phone.clock.now))
            let group = try await phone.share.startGroup(name: "Béla")
            #expect(group.owner && phone.share.group == group)
            #expect(phone.share.groupInvite?.joinKey == "join")
            phone.share.markShared(with: ["u2"], token: "another")
            #expect(phone.share.sharedWith.isEmpty)
            phone.share.markShared(with: ["u2"], token: "AbCdEfGhIjKl")
            #expect(phone.share.sharedWith == ["u2"])
            try await phone.share.leaveGroup()
            #expect(phone.share.group == nil)
            #expect(phone.sent("DELETE", "/members/AbCdEfGhIjKl").count == 1)
            #expect(phone.share.isActive)
        }
    }

    @MainActor @Suite struct GroupJoinTests {
        private let invite = GroupInvite(groupToken: "GrOuPtOkEn12", joinKey: "key")

        private func joining(_ status: Int) throws -> Sharing {
            let phone = try Sharing()
            phone.server.handler = { request in
                request.path.hasSuffix("/members") ? .json(#"{"url":"https://x/g/GrOuPtOkEn12"}"#, status: status)
                    : .json(#"{"token":"AbCdEfGhIjKl","ownerKey":"owner","url":"https://x/s/AbCdEfGhIjKl"}"#)
            }
            phone.tracker.start(ride(from: phone.clock.now))
            phone.share.offer(invite)
            return phone
        }

        @Test func invitesSayWhoSendsThem() async throws {
            let phone = try joining(200)
            try await phone.share.join(invite, name: " Anna ")
            #expect(phone.share.pendingInvite == nil)
            #expect(phone.share.groupInvite?.fromName == "Anna")
            phone.share.stop()
            #expect(phone.share.groupInvite == nil)
        }

        @Test(arguments: [(409, true), (410, false), (404, false)])
        func aRefusedJoinSaysWhyAndTakesBackItsShare(status: Int, keepsInvite: Bool) async throws {
            let phone = try joining(status)
            await #expect(throws: APIError.rejected(status == 409 ? "A közös út megtelt, már nem lehet csatlakozni." : "Ez a közös út már véget ért.")) {
                try await phone.share.join(invite, name: "Anna")
            }
            #expect((phone.share.pendingInvite != nil) == keepsInvite)
            #expect(phone.share.state == .idle)
        }

        @Test func aRefusedJoinLeavesARunningShareAlone() async throws {
            let phone = try joining(410)
            try await phone.share.start()
            await #expect(throws: (any Error).self) { try await phone.share.join(invite, name: "Anna") }
            #expect(phone.share.isActive)
        }
    }

    @MainActor @Suite struct ShareViewerTests {
        private nonisolated static let active = #"{"status":"active","updatedAt":1}"#

        private func client(_ server: FakeServer, _ clock: VirtualClock) -> ShareClient {
            ShareClient(config: testConfig, transport: server, streams: server, clock: clock.clock)
        }

        @Test func followsTheStreamToItsEnd() async {
            let server = FakeServer(), clock = VirtualClock()
            server.streams = { _ in
                .of(["event: state\ndata: \(Self.active)\n\n", ": hb\n\n", "event: state\ndata: {\"status\":\"ended\"}\n\n"])
            }
            var statuses: [String] = []
            for await event in client(server, clock).watchShare("AbCdEfGhIjKl") {
                if case .update(let view, _) = event { statuses.append(view.status) }
            }
            #expect(statuses == ["active", "ended"])
            #expect(server.requests.map(\.path) == ["/api/view/AbCdEfGhIjKl/stream"])
        }

        @Test func aBrokenStreamShowsTheLatestStateAndConnectsAgain() async {
            let server = FakeServer { _ in .json(Self.active) }, clock = VirtualClock()
            let attempts = Attempts()
            server.streams = { _ in
                if await attempts.next() == 1 { throw URLError(.networkConnectionLost) }
                return .of([#"{"status":"ended"}"#], status: 404)
            }
            var seen: [String] = []
            let task = Task {
                for await event in client(server, clock).watchShare("AbCdEfGhIjKl") {
                    switch event {
                    case .update(let view, _): seen.append(view.status)
                    case .connection(let lost): seen.append(lost ? "lost" : "up")
                    }
                }
            }
            await clock.advance(seconds: 3)
            await task.value
            #expect(seen == ["lost", "active", "ended"])
        }
    }
}

private actor Attempts {
    private var count = 0
    func next() -> Int { count += 1; return count }
}

@MainActor @Suite struct FriendsTests {
    private func make(_ server: FakeServer) -> Friends {
        struct Token: TokenProvider { func idToken(forceRefresh: Bool) async throws -> String? { "t" } }
        struct Saved: Encodable { var user: AccountUser; var refreshToken: String }
        let secrets = MemoryStore()
        secrets.setValue("account", Saved(user: AccountUser(uid: "me"), refreshToken: "r"))
        return Friends(
            backend: BackendClient(config: testConfig, transport: server, tokens: Token()),
            account: Account(FirebaseAuth(config: testConfig.firebase, transport: server, secrets: secrets), isAvailable: true)
        )
    }

    private let list = #"{"available":true,"friends":[{"uid":"a","name":"Anna"}],"incoming":[{"uid":"b","name":"Béla","isPro":true}],"outgoing":[{"email":"c@d.hu"}]}"#

    @Test func loadsAcceptsAndRemoves() async throws {
        let list = list
        let server = FakeServer { $0.method == "GET" ? .json(list) : .json(#"{"sent":2}"#) }
        let friends = make(server)
        try await friends.refresh()
        #expect(friends.isAvailable && friends.isLoaded)
        #expect(friends.friends.map(\.name) == ["Anna"])
        #expect(friends.outgoing == ["c@d.hu"])
        try await friends.remove(friends.friends[0])
        #expect(friends.friends.isEmpty)
        #expect(try await friends.share(ShareHandoff(token: "T"), with: ["a", "b"]) == 2)
        #expect(server.requests.last?.path == "/api/user/friends/share" || server.requests.last?.path == "/user/friends/share")
    }

    @Test func anAnsweredRequestMovesAmongTheFriends() async throws {
        let list = list
        let server = FakeServer { $0.method == "GET" ? .json(list) : .json("{}") }
        let friends = make(server)
        try await friends.refresh()
        // The list after the answer does not come: what the phone knows has to do.
        server.handler = { request in
            if request.method == "GET" { throw URLError(.timedOut) }
            return .json("{}")
        }
        try await friends.accept(friends.incoming[0])
        #expect(friends.friends.map(\.name) == ["Anna", "Béla"])
        #expect(friends.incoming.isEmpty)
        try await friends.request(" E@F.hu ")
        #expect(friends.outgoing == ["e@f.hu", "c@d.hu"])
        try await friends.withdraw("c@d.hu")
        #expect(friends.outgoing == ["e@f.hu"])
        #expect(server.requests.last?.fields["email"] as? String == "c@d.hu")
        friends.forget()
        #expect(friends.friends.isEmpty && friends.outgoing.isEmpty && !friends.isLoaded)
    }

    @Test func aGroupInviteSaysWhereTheTripGoes() async throws {
        let server = FakeServer { _ in .json(#"{"sent":1}"#) }
        let invite = GroupInvite(groupToken: "G", joinKey: "K", route: "7E", final: "Kelenföld")
        #expect(try await make(server).invite(["a"], to: invite) == 1)
        let sent = try #require(server.requests.last)
        #expect(sent.path.hasSuffix("/user/friends/group-invite"))
        #expect(sent.fields["uids"] as? [String] == ["a"])
        #expect(sent.fields.compactMapValues { $0 as? String } == ["groupToken": "G", "joinKey": "K", "route": "7E", "final": "Kelenföld"])
    }

    @Test func checksTheAddressBeforeAsking() async {
        let server = FakeServer()
        let friends = make(server)
        for bad in ["", "nincs", "a@b", "a b@c.hu", "a@b..hu"] {
            await #expect(throws: FriendsError.invalid) { try await friends.request(bad) }
        }
        #expect(server.requests.isEmpty)
        #expect(Friends.normalizedEmail("  Valaki@Pelda.HU ") == "valaki@pelda.hu")
    }

    @Test func failuresSayWhatHappened() async {
        for (status, error) in [(400, FriendsError.invalid), (403, .needsGoogle), (404, .notFound), (429, .rateLimited), (500, .server)] {
            let friends = make(FakeServer { _ in .json("{}", status: status) })
            await #expect(throws: error) { try await friends.refresh() }
        }
        let expired = make(FakeServer { _ in throw APIError.rejected("Lejárt.") })
        await #expect(throws: APIError.rejected("Lejárt.")) { try await expired.refresh() }
        let offline = make(FakeServer { _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: FriendsError.network) { try await offline.refresh() }
    }
}
