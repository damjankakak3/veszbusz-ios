import Foundation
import Observation

public struct Friend: Hashable, Sendable, Codable, Identifiable {
    public var uid: String
    public var name: String
    public var email: String?
    public var photoUrl: String?

    public var id: String { uid }
}

/// What a shared trip is about, for the message sent to friends.
public struct ShareHandoff: Hashable, Sendable {
    public var token: String
    public var route: String?
    public var final: String?
    public var eta: String?

    public init(token: String, snapshot: ShareSnapshot? = nil) {
        self.token = token
        guard let snapshot, let last = snapshot.legs.last else { return }
        let leg = snapshot.legs.first { $0.status == "current" } ?? snapshot.legs.first { $0.status == "upcoming" } ?? last
        route = leg.route.short.nonBlank
        final = snapshot.final?.stopName ?? last.alight.nonBlank
        eta = snapshot.final?.eta ?? last.arrival
    }
}

public enum FriendsError: LocalizedError, Hashable, Sendable {
    case network, rateLimited, needsGoogle, invalid, notFound, server

    public init(status: Int) {
        self = switch status {
        case 400: .invalid
        case 401, 403: .needsGoogle
        case 404: .notFound
        case 429: .rateLimited
        default: .server
        }
    }

    public var errorDescription: String? {
        switch self {
        case .network: "Nincs internetkapcsolat."
        case .rateLimited: "Túl sok kérés, várj egy kicsit."
        case .needsGoogle: "Ehhez Google-fiókkal kell bejelentkezni."
        case .invalid: "Ez nem tűnik jó e-mail-címnek."
        case .notFound: "Ez már nincs meg. Frissítsd a listát."
        case .server: "A szerver most nem érhető el, próbáld újra később."
        }
    }
}

/// People who can get each other's trips with one tap.
@MainActor @Observable
public final class Friends {
    public private(set) var friends: [Friend] = []
    public private(set) var incoming: [Friend] = []
    /// Addresses asked, not answered yet.
    public private(set) var outgoing: [String] = []
    public private(set) var isLoaded = false
    /// Off for accounts the server cannot match by address.
    public private(set) var isAvailable = false

    @ObservationIgnored private let backend: BackendClient
    @ObservationIgnored private let account: Account
    /// Whose list this is.
    @ObservationIgnored private var uid: String?

    public init(backend: BackendClient, account: Account) {
        self.backend = backend
        self.account = account
    }

    public nonisolated static func normalizedEmail(_ raw: String) -> String? {
        let email = raw.trimmed.lowercased()
        return email.count <= 254 && email.matches(#"^[^\s@]{1,64}@[^\s@.]+(\.[^\s@.]+)+$"#) ? email : nil
    }

    private struct ListResponse: Decodable, Sendable {
        struct Outgoing: Decodable, Sendable { var email: String }
        var available: Bool?
        var friends: [Friend]?
        var incoming: [Friend]?
        var outgoing: [Outgoing]?
    }

    private struct Sent: Decodable, Sendable { var sent: Int? }
    private struct Nothing: Decodable, Sendable {}

    private func call<T: Decodable & Sendable>(
        _ path: String = "", _ body: (any Encodable & Sendable)? = nil, as type: T.Type = T.self
    ) async throws -> T {
        let result: HTTPResult
        do {
            result = try await backend.send("user/friends" + path, method: body == nil ? "GET" : "POST", body: body, authenticated: true)
        } catch where error.isCancellation {
            throw error
        } catch APIError.notSignedIn {
            throw FriendsError.needsGoogle
        } catch let error as APIError {
            throw error // Says why, like an expired sign-in.
        } catch {
            throw FriendsError.network
        }
        guard result.isSuccess else { throw FriendsError(status: result.status) }
        if T.self == Nothing.self { return Nothing() as! T }
        do { return try JSONDecoder().decode(T.self, from: result.data) } catch { throw FriendsError.server }
    }

    private func reset(for uid: String?) {
        self.uid = uid
        friends = []
        incoming = []
        outgoing = []
        isLoaded = false
        isAvailable = false
    }

    /// Nobody is signed in any more: the old account's friends must not stay on screen.
    func forget() { reset(for: nil) }

    public func refresh() async throws {
        let current = account.user?.uid
        if uid != current { reset(for: current) }
        guard current != nil else { return }
        let answer: ListResponse = try await call()
        // The account may have changed while the request ran.
        guard account.user?.uid == current else { return }
        friends = answer.friends ?? []
        incoming = answer.incoming ?? []
        outgoing = (answer.outgoing ?? []).map(\.email)
        isAvailable = answer.available ?? false
        isLoaded = true
    }

    public func request(_ email: String) async throws {
        guard let email = Self.normalizedEmail(email) else { throw FriendsError.invalid }
        let _: Nothing = try await call("/request", ["email": email])
        if !outgoing.contains(email) { outgoing.insert(email, at: 0) }
        try? await refresh()
    }

    public func accept(_ friend: Friend) async throws {
        let _: Nothing = try await call("/accept", ["uid": friend.uid])
        incoming.removeAll { $0.uid == friend.uid }
        friends = (friends + [friend]).distinct(by: \.uid).sorted { $0.name.lowercased() }
        try? await refresh()
    }

    /// Ends a friendship or turns a request down.
    public func remove(_ friend: Friend) async throws {
        let _: Nothing = try await call("/remove", ["uid": friend.uid])
        incoming.removeAll { $0.uid == friend.uid }
        friends.removeAll { $0.uid == friend.uid }
    }

    public func withdraw(_ email: String) async throws {
        let _: Nothing = try await call("/remove", ["email": email])
        outgoing.removeAll { $0 == email }
    }

    /// Returns how many of them got it.
    public func share(_ trip: ShareHandoff, with uids: [String]) async throws -> Int {
        struct Body: Encodable, Sendable { var uids: [String]; var token: String; var route: String?; var final: String?; var eta: String? }
        let answer: Sent = try await call(
            "/share", Body(uids: uids, token: trip.token, route: trip.route, final: trip.final, eta: trip.eta)
        )
        return answer.sent ?? 0
    }

    public func invite(_ uids: [String], to invite: GroupInvite) async throws -> Int {
        struct Body: Encodable, Sendable {
            var uids: [String]; var groupToken: String; var joinKey: String; var route: String?; var final: String?
        }
        let answer: Sent = try await call("/group-invite", Body(
            uids: uids, groupToken: invite.groupToken, joinKey: invite.joinKey, route: invite.route, final: invite.final
        ))
        return answer.sent ?? 0
    }
}
