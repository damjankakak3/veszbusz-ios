import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keys and addresses the app is built with. Never committed.
public struct CoreConfig: Sendable {
    public var bkkBaseURL = "https://futar.bkk.hu/api/query/v1/ws/otp/api/where/"
    public var bkkKey: String
    /// Sent to our own backend's config endpoint.
    public var clientKey: String
    public var backendBaseURL: String
    public var shareBaseURL: String
    /// Signing in is hidden without these.
    public var firebase: FirebaseConfig?
    public var appVersion: String

    public init(
        bkkKey: String, clientKey: String, backendBaseURL: String = "https://veszbusz.xtn.hu/api/",
        shareBaseURL: String = "https://vbs.xtn.hu/", firebase: FirebaseConfig? = nil, appVersion: String
    ) {
        self.backendBaseURL = backendBaseURL
        self.shareBaseURL = shareBaseURL
        self.bkkKey = bkkKey
        self.clientKey = clientKey
        self.firebase = firebase
        self.appVersion = appVersion
    }
}

/// The app's registration with Google, for signing in.
public struct FirebaseConfig: Sendable {
    public var apiKey: String
    public var clientId: String
    /// The registered bundle id; a sideloaded copy may run under another.
    public var bundleId: String

    public init(apiKey: String, clientId: String, bundleId: String) {
        self.apiKey = apiKey
        self.clientId = clientId
        self.bundleId = bundleId
    }

    /// "com.googleusercontent.apps.123-abc", where the sign-in page returns to.
    public var callbackScheme: String { clientId.split(separator: ".").reversed().joined(separator: ".") }
    public var redirectURI: String { callbackScheme + ":/oauth2redirect" }
}

public struct HTTPResult: Sendable {
    public var status: Int
    public var data: Data
    /// Names in lowercase.
    public var headers: [String: String] = [:]

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// The one door to the network, replaced in tests.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResult
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        // The other one starts again with every byte that trickles in, and a ride waits for each answer before it asks again.
        configuration.timeoutIntervalForResource = 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> HTTPResult {
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let headers = Dictionary((http?.allHeaderFields ?? [:]).map { ("\($0.key)".lowercased(), "\($0.value)") }) { $1 }
        return HTTPResult(status: http?.statusCode ?? 0, data: data, headers: headers)
    }
}

/// Asks once more when the connection broke under a question, as it does when
/// the phone wakes up or changes from Wi-Fi to mobile data. Only what changes
/// nothing on the server is asked twice.
public struct RetryingTransport: HTTPTransport {
    private let base: any HTTPTransport

    public init(_ base: any HTTPTransport) { self.base = base }

    public func send(_ request: URLRequest) async throws -> HTTPResult {
        do {
            return try await base.send(request)
        } catch let error as URLError where error.code == .networkConnectionLost && (request.httpMethod ?? "GET") == "GET" {
            try Task.checkCancellation()
            return try await base.send(request)
        }
    }
}

public enum APIError: LocalizedError, Hashable, Sendable {
    case http(Int)
    /// The server answered, but not with usable data.
    case rejected(String)
    case notSignedIn

    public var errorDescription: String? {
        switch self {
        case .http(429): "Túl sok kérés, várj egy percet."
        case .http(let code) where code >= 500: "A szerver most nem érhető el, próbáld újra később."
        case .http(let code): "Hiba történt (\(code))."
        case .rejected(let message): message
        case .notSignedIn: "Ehhez be kell jelentkezni."
        }
    }
}

extension Error {
    /// How long to wait before asking again after so many failures in a row.
    public func retrySeconds(after failures: Int) -> Int {
        if case .http(429) = self as? APIError { return 60 }
        return [5, 10, 20, 60][(failures - 1).clamped(to: 0...3)]
    }

    /// What to tell the rider.
    public var userMessage: String {
        if let error = self as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "Nincs internetkapcsolat."
            case .timedOut: return "A szerver nem válaszolt időben."
            default: return "Nem sikerült kapcsolódni a szerverhez."
            }
        }
        if self is DecodingError { return "Hibás válasz érkezett a szervertől." }
        return (self as? LocalizedError)?.errorDescription ?? "Ismeretlen hiba történt."
    }

    public var isCancellation: Bool { self is CancellationError || (self as? URLError)?.code == .cancelled }
}

/// Successful values kept for a while, with one request per key at a time. A
/// caller that goes away does not cancel the request others wait for.
public actor TimedCache<Key: Hashable & Sendable, Value: Sendable> {
    public struct Entry: Sendable {
        public var value: Value
        public var receivedAtMs: Int
        /// Asking again failed: only for those who say how old is still good enough.
        fileprivate var isOutdated = false
    }

    private let ttlMs: Int
    private let maxEntries: Int
    private let nowMs: @Sendable () -> Int
    private var entries: [Key: Entry] = [:]
    private var inFlight: [Key: Task<Entry, any Error>] = [:]

    public init(ttlMs: Int, maxEntries: Int = 32, nowMs: @escaping @Sendable () -> Int = { Date().epochMs }) {
        self.ttlMs = ttlMs
        self.maxEntries = maxEntries
        self.nowMs = nowMs
    }

    /// The phone's clock may be set back. What then comes from the future would never get old.
    private nonisolated func ageMs(_ entry: Entry) -> Int {
        let age = nowMs() - entry.receivedAtMs
        return age < -1_000 ? .max : max(age, 0)
    }

    public nonisolated func remainingMs(_ entry: Entry) -> Int { (ttlMs - min(ageMs(entry), ttlMs)).atLeast(0) }

    public func cached(_ key: Key, maxAgeMs: Int? = nil) -> Value? {
        guard let entry = entries[key], !entry.isOutdated || maxAgeMs != nil,
              ageMs(entry) < maxAgeMs ?? ttlMs else { return nil }
        return entry.value
    }

    public func store(_ key: Key, _ value: Value) { insert(key, Entry(value: value, receivedAtMs: nowMs())) }

    public func get(_ key: Key, force: Bool = false, load: @escaping @Sendable () async throws -> Value) async throws -> Entry {
        if !force, let entry = entries[key], !entry.isOutdated, remainingMs(entry) > 0 { return entry }
        if let running = inFlight[key] { return try await running.value }
        let nowMs = nowMs
        let task = Task { Entry(value: try await load(), receivedAtMs: nowMs()) }
        inFlight[key] = task
        do {
            let entry = try await task.value
            inFlight[key] = nil
            insert(key, entry)
            return entry
        } catch {
            inFlight[key] = nil
            // A failed refresh must not revive an older value.
            entries[key]?.isOutdated = true
            throw error
        }
    }

    private func insert(_ key: Key, _ entry: Entry) {
        entries[key] = entry
        if entries.count > maxEntries, let oldest = entries.min(by: { $0.value.receivedAtMs < $1.value.receivedAtMs })?.key {
            entries[oldest] = nil
        }
    }
}

/// The answer of `work`, or nil when it takes longer than `patience`. The work itself goes on.
func answer<T: Sendable>(within patience: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
    let (answers, reply) = AsyncStream.makeStream(of: T?.self)
    Task { reply.yield(await work()) }
    let limit = Task {
        try await Task.sleep(for: patience)
        reply.yield(nil)
    }
    defer { limit.cancel() }
    for await answer in answers { return answer }
    return nil
}

extension Result where Failure == any Error {
    /// `Result`'s own initializer takes an async body only from Swift 6.4, and Xcode 26.3 builds the app for iOS 18.
    public static func awaiting(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> Success) async -> Self {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
}

/// Runs `transform` over the elements with a limited number at a time, keeping order.
public func concurrentMap<T: Sendable, R: Sendable>(
    _ items: [T], limit: Int = 4, _ transform: @escaping @Sendable (T) async -> R
) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        func start() {
            guard next < items.count else { return }
            let index = next, item = items[index]
            next += 1
            group.addTask { (index, await transform(item)) }
        }
        for _ in 0..<limit.atLeast(1) { start() }
        while let (index, value) = await group.next() {
            results[index] = value
            start()
        }
        return results.compactMap { $0 }
    }
}
