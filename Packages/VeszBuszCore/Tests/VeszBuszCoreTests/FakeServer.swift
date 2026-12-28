import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import VeszBuszCore

/// Answers requests from a closure and remembers them.
final class FakeServer: HTTPTransport, StreamTransport, @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        /// Path and query, without the host.
        var path: String
        /// Names in lowercase.
        var headers: [String: String]
        var body: Data

        func json<T: Decodable>(_ type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: body) }
        var fields: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }

    typealias Handler = @Sendable (Request) async throws -> HTTPResult
    typealias StreamHandler = @Sendable (Request) async throws -> HTTPStream

    private let lock = NSLock()
    private var _requests: [Request] = []
    private var _handler: Handler
    private var _streams: StreamHandler = { _ in throw URLError(.cannotConnectToHost) }

    init(_ handler: @escaping Handler = { _ in .json("{}") }) { _handler = handler }

    var requests: [Request] { lock.withLock { _requests } }
    var handler: Handler {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }
    var streams: StreamHandler {
        get { lock.withLock { _streams } }
        set { lock.withLock { _streams = newValue } }
    }

    private func record(_ request: URLRequest) -> Request {
        let url = request.url!
        let seen = Request(
            method: request.httpMethod ?? "GET", path: url.path + (url.query.map { "?" + $0 } ?? ""),
            headers: Dictionary((request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }) { $1 }, body: request.httpBody ?? Data()
        )
        lock.withLock { _requests.append(seen) }
        return seen
    }

    func send(_ request: URLRequest) async throws -> HTTPResult { try await handler(record(request)) }
    func open(_ request: URLRequest) async throws -> HTTPStream { try await streams(record(request)) }
}

extension HTTPResult {
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> HTTPResult {
        HTTPResult(status: status, data: Data(text.utf8), headers: headers)
    }

    static func json(_ value: [String: Any], status: Int = 200) -> HTTPResult {
        HTTPResult(status: status, data: try! JSONSerialization.data(withJSONObject: value))
    }
}

extension HTTPStream {
    /// Sends the pieces, then ends.
    static func of(_ pieces: [String], status: Int = 200) -> HTTPStream {
        HTTPStream(status: status, chunks: AsyncThrowingStream { output in
            for piece in pieces { output.yield(Data(piece.utf8)) }
            output.finish()
        })
    }
}

let testConfig = CoreConfig(
    bkkKey: "k", clientKey: "client", backendBaseURL: "https://api.test/",
    shareBaseURL: "https://share.test/",
    firebase: FirebaseConfig(apiKey: "key", clientId: "123-abc.apps.googleusercontent.com", bundleId: "com.example.app"), appVersion: "1.0"
)
