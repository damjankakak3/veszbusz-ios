import Foundation
import Observation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AccountUser: Hashable, Sendable, Codable {
    public var uid: String
    public var email: String?
    public var name: String?
    public var photoURL: String?
}

/// Google sign-in for our Firebase project over plain HTTPS, without Google's SDKs.
public actor FirebaseAuth: TokenProvider {
    private struct Saved: Codable {
        var user: AccountUser
        var refreshToken: String
    }

    private static let key = "account"

    private let config: FirebaseConfig?
    private let transport: any HTTPTransport
    /// The keychain in the app.
    private let secrets: any KeyValueStore
    private let nowMs: @Sendable () -> Int
    private var saved: Saved?
    private var token: (value: String, expiresAtMs: Int)?
    private var refreshing: Task<String, any Error>?
    /// Google took the sign-in back: only signing in again helps.
    public private(set) var hasExpired = false

    public nonisolated let initialUser: AccountUser?

    public init(
        config: FirebaseConfig?, transport: any HTTPTransport, secrets: any KeyValueStore,
        nowMs: @escaping @Sendable () -> Int = { Date().epochMs }
    ) {
        self.config = config
        self.transport = transport
        self.secrets = secrets
        self.nowMs = nowMs
        let stored: Saved? = secrets.value(Self.key)
        saved = stored
        initialUser = stored?.user
    }

    public var user: AccountUser? { saved?.user }

    /// Trades the code from Google's sign-in page for an account.
    public func signIn(code: String, verifier: String) async throws -> AccountUser {
        guard let config else { throw APIError.rejected("A bejelentkezés ebben a változatban nem érhető el.") }
        struct GoogleTokens: Decodable { var id_token: String }
        let google: GoogleTokens = try await post("https://oauth2.googleapis.com/token", form: [
            ("client_id", config.clientId), ("code", code), ("code_verifier", verifier),
            ("grant_type", "authorization_code"), ("redirect_uri", config.redirectURI),
        ])
        return try await signIn(googleIdToken: google.id_token)
    }

    public func signIn(googleIdToken: String) async throws -> AccountUser {
        guard let config else { throw APIError.notSignedIn }
        struct Request: Encodable {
            var postBody: String
            var requestUri = "http://localhost"
            var returnSecureToken = true
            var returnIdpCredential = true
        }
        struct Response: Decodable {
            var localId: String
            var idToken: String
            var refreshToken: String
            var expiresIn: String
            var email: String?
            var displayName: String?
            var photoUrl: String?
        }
        let body = Request(postBody: Self.form([("id_token", googleIdToken), ("providerId", "google.com")]))
        let answer: Response = try await post(
            "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=\(config.apiKey)",
            data: JSONEncoder().encode(body), type: "application/json"
        )
        // The favourites and rides on this phone belong to the account signed in now.
        if let saved, saved.user.uid != answer.localId {
            throw APIError.rejected("Ez egy másik Google-fiók. Ehhez előbb jelentkezz ki.")
        }
        let user = AccountUser(uid: answer.localId, email: answer.email, name: answer.displayName, photoURL: answer.photoUrl)
        store(Saved(user: user, refreshToken: answer.refreshToken))
        token = (answer.idToken, nowMs() + (Int(answer.expiresIn) ?? 3_600) * 1000)
        return user
    }

    public func signOut() {
        refreshing?.cancel()
        refreshing = nil
        token = nil
        store(nil)
    }

    /// Removes the account from our Firebase project, not only its data.
    public func deleteIdentity() async throws {
        guard let config, let token = try await idToken(forceRefresh: false) else { throw APIError.notSignedIn }
        struct Response: Decodable {}
        let _: Response = try await post(
            "https://identitytoolkit.googleapis.com/v1/accounts:delete?key=\(config.apiKey)",
            data: JSONEncoder().encode(["idToken": token]), type: "application/json"
        )
    }

    private func store(_ saved: Saved?) {
        self.saved = saved
        hasExpired = false
        secrets.setValue(Self.key, saved)
    }

    public func idToken(forceRefresh: Bool) async throws -> String? {
        guard let saved else { return nil }
        // Five minutes early, so it does not run out on the way.
        if !forceRefresh, let token, token.expiresAtMs - nowMs() > 5 * 60_000 { return token.value }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh(saved) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh(_ known: Saved) async throws -> String {
        struct Response: Decodable {
            var id_token: String
            var refresh_token: String
            var expires_in: String
        }
        do {
            let answer: Response = try await post(
                "https://securetoken.googleapis.com/v1/token?key=\(config?.apiKey ?? "")",
                form: [("grant_type", "refresh_token"), ("refresh_token", known.refreshToken)]
            )
            guard saved?.user.uid == known.user.uid else { throw CancellationError() }
            store(Saved(user: known.user, refreshToken: answer.refresh_token))
            token = (answer.id_token, nowMs() + (Int(answer.expires_in) ?? 3_600) * 1000)
            return answer.id_token
        } catch APIError.http(400), APIError.http(403) {
            // Revoked, or the account is gone: signing in again is the only way.
            if saved?.user.uid == known.user.uid { hasExpired = true }
            throw APIError.rejected("Lejárt a bejelentkezés, jelentkezz be újra.")
        }
    }

    // MARK: Requests

    private func post<T: Decodable>(_ url: String, form: [(String, String)]) async throws -> T {
        try await post(url, data: Data(Self.form(form).utf8), type: "application/x-www-form-urlencoded")
    }

    private func post<T: Decodable>(_ url: String, data: Data, type: String) async throws -> T {
        guard let url = URL(string: url) else { throw APIError.rejected("Hibás kérés.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        // Google ties the key to the registered app.
        request.setValue(config?.bundleId, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        let result = try await transport.send(request)
        guard result.isSuccess else { throw APIError.http(result.status) }
        return try JSONDecoder().decode(T.self, from: result.data)
    }

    public static func form(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }
}

/// Who is signed in, for the screens.
@MainActor @Observable
public final class Account {
    public private(set) var user: AccountUser?
    /// Still known here, but nothing goes to the server until the rider signs in again.
    public private(set) var needsSignIn = false
    @ObservationIgnored private let auth: FirebaseAuth
    public let isAvailable: Bool

    public init(_ auth: FirebaseAuth, isAvailable: Bool) {
        self.auth = auth
        self.isAvailable = isAvailable
        user = auth.initialUser
    }

    public var isSignedIn: Bool { user != nil }

    public func signIn(code: String, verifier: String) async throws {
        user = try await auth.signIn(code: code, verifier: verifier)
        needsSignIn = false
    }

    /// Looks whether the last request found the sign-in expired.
    public func checkSession() async { needsSignIn = await auth.hasExpired }

    /// False when Google refuses, which it does when the sign-in is old.
    func deleteIdentity() async -> Bool { (try? await auth.deleteIdentity()) != nil }

    public func signOut() async {
        await auth.signOut()
        user = nil
        needsSignIn = false
    }
}
