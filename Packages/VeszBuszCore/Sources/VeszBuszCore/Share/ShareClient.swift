import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A response read as it arrives.
public struct HTTPStream: Sendable {
    public var status: Int
    public var chunks: AsyncThrowingStream<Data, any Error>
}

public protocol StreamTransport: Sendable {
    func open(_ request: URLRequest) async throws -> HTTPStream
}

/// Streams with a delegate, which also hands over the empty lines that end an
/// event (`URLSession.AsyncBytes.lines` leaves them out).
public struct URLSessionStreamTransport: StreamTransport {
    public init() {}

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let chunks: AsyncThrowingStream<Data, any Error>
        private let output: AsyncThrowingStream<Data, any Error>.Continuation
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Int, any Error>?

        override init() { (chunks, output) = AsyncThrowingStream.makeStream() }

        func status(of start: () -> Void) async throws -> Int {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting = continuation }
                start()
            }
        }

        private func answer(_ result: Result<Int, any Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<Int, any Error>? in
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            answer(.success((response as? HTTPURLResponse)?.statusCode ?? 0))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { output.yield(data) }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            answer(.failure(error ?? URLError(.badServerResponse)))
            output.finish(throwing: error)
            session.finishTasksAndInvalidate()
        }
    }

    public func open(_ request: URLRequest) async throws -> HTTPStream {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60 // the server sends a heartbeat well within
        configuration.timeoutIntervalForResource = 24 * 3_600
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = Delegate()
        let task = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil).dataTask(with: request)
        let status = try await withTaskCancellationHandler {
            try await delegate.status { task.resume() }
        } onCancel: { task.cancel() }
        let (chunks, output) = AsyncThrowingStream<Data, any Error>.makeStream()
        let pump = Task {
            do {
                for try await chunk in delegate.chunks { output.yield(chunk) }
                output.finish()
            } catch { output.finish(throwing: error) }
        }
        output.onTermination = { _ in
            pump.cancel()
            task.cancel()
        }
        return HTTPStream(status: status, chunks: chunks)
    }
}

/// Server-sent events, fed with bytes as they come.
public struct SSEParser {
    public struct Event: Hashable, Sendable {
        public var name: String
        public var data: String
    }

    private var pending = Data()
    private var name: String?
    private var lines: [String] = []

    public mutating func feed(_ chunk: Data) -> [Event] {
        pending.append(chunk)
        var events: [Event] = []
        while let end = pending.firstIndex(of: 0x0A) {
            var line = pending[pending.startIndex..<end]
            if line.last == 0x0D { line = line.dropLast() }
            if let event = self.line(String(decoding: line, as: UTF8.self)) { events.append(event) }
            pending = Data(pending[(end + 1)...])
        }
        return events
    }

    public mutating func line(_ raw: String) -> Event? {
        if raw.isEmpty {
            defer {
                name = nil
                lines = []
            }
            return lines.isEmpty ? nil : Event(name: name ?? "message", data: lines.joined(separator: "\n"))
        }
        if raw.hasPrefix(":") { return nil }
        let value = raw.after(":", else: "")
        switch raw.before(":") {
        case "event": name = value.removingPrefix(" ")
        case "data": lines.append(value.removingPrefix(" "))
        default: break
        }
        return nil
    }
}

public struct ShareSession: Hashable, Sendable, Codable {
    public var token: String
    public var ownerKey: String
    public var url: String
}

/// A group trip this phone's share is part of.
public struct GroupSession: Hashable, Sendable {
    public var token: String
    public var joinKey: String
    public var url: String
    public var owner: Bool
}

public enum ViewerEvent<Value: Sendable>: Sendable {
    case update(Value, receivedAtMs: Int)
    case connection(lost: Bool)
}

/// The live-share server.
public struct ShareClient: Sendable {
    public let config: CoreConfig
    public let transport: any HTTPTransport
    public let streams: any StreamTransport
    public var clock = TrackerClock.system
    private static let retryDelaysMs = [2_000, 5_000, 10_000, 30_000]

    public struct EndRequest: Codable, Hashable, Sendable {
        public var reason: String
        public var snapshot: ShareSnapshot?
    }

    public init(config: CoreConfig, transport: any HTTPTransport, streams: any StreamTransport, clock: TrackerClock = .system) {
        self.config = config
        self.transport = transport
        self.streams = streams
        self.clock = clock
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: config.shareBaseURL + path) else { throw APIError.rejected("Hibás kérés.") }
        return URLRequest(url: url)
    }

    private func send(
        _ path: String, _ method: String, owner: String? = nil, body: (any Encodable)? = nil, headers: [String: String] = [:]
    ) async throws -> HTTPResult {
        var request = try request(path)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let owner { request.setValue("Bearer \(owner)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return try await transport.send(request)
    }

    private func decode<T: Decodable>(_ result: HTTPResult) throws -> T {
        guard result.isSuccess else { throw APIError.http(result.status) }
        return try JSONDecoder().decode(T.self, from: result.data)
    }

    // MARK: Sharing

    public func create(routine: Bool) async throws -> ShareSession {
        try decode(await send(
            "api/shares", "POST", body: ["kind": routine ? "routine" : "single"], headers: ["x-veszbusz-key": config.clientKey]
        ))
    }

    /// The status code, for the caller to act on.
    public func update(_ session: ShareSession, _ snapshot: ShareSnapshot) async throws -> Int {
        try await send("api/shares/\(session.token)/state", "PUT", owner: session.ownerKey, body: snapshot).status
    }

    public func end(_ token: String, ownerKey: String, _ request: EndRequest) async throws -> Int {
        try await send("api/shares/\(token)/end", "POST", owner: ownerKey, body: request).status
    }

    public func createGroup(_ session: ShareSession, name: String) async throws -> GroupSession {
        struct Response: Decodable { var token: String; var joinKey: String; var url: String }
        let answer: Response = try decode(await send(
            "api/groups", "POST", owner: session.ownerKey, body: ["shareToken": session.token, "name": name]
        ))
        return GroupSession(token: answer.token, joinKey: answer.joinKey, url: answer.url, owner: true)
    }

    public func joinGroup(_ token: String, joinKey: String, _ session: ShareSession, name: String) async throws -> GroupSession {
        struct Response: Decodable { var url: String }
        let answer: Response = try decode(await send(
            "api/groups/\(token)/members", "POST", owner: session.ownerKey,
            body: ["shareToken": session.token, "joinKey": joinKey, "name": name]
        ))
        return GroupSession(token: token, joinKey: joinKey, url: answer.url, owner: false)
    }

    public func leaveGroup(_ token: String, _ session: ShareSession) async throws -> Int {
        try await send("api/groups/\(token)/members/\(session.token)", "DELETE", owner: session.ownerKey).status
    }

    // MARK: Watching

    public func watchShare(_ token: String) -> AsyncStream<ViewerEvent<PublicShareView>> {
        watch("api/view/\(token)") { $0.isEnded }
    }

    public func watchGroup(_ token: String) -> AsyncStream<ViewerEvent<PublicGroupView>> {
        watch("api/view/g/\(token)") { $0.isEnded }
    }

    /// Follows a view until it ends, connecting again whenever the stream breaks.
    private func watch<T: Decodable & Sendable>(
        _ path: String, isEnded: @escaping @Sendable (T) -> Bool
    ) -> AsyncStream<ViewerEvent<T>> {
        AsyncStream { output in
            let task = Task {
                var failures = 0
                while !Task.isCancelled {
                    var opened = false
                    if await follow(path, isEnded: isEnded, opened: &opened, to: output) { break }
                    if Task.isCancelled { break }
                    if opened { failures = 0 }
                    output.yield(.connection(lost: true))
                    // The latest state even while the stream is down.
                    if let view: T = await fetch(path) {
                        output.yield(.update(view, receivedAtMs: clock.nowMs))
                        if isEnded(view) { break }
                    }
                    guard (try? await clock.sleep(Self.retryDelaysMs[min(failures, Self.retryDelaysMs.count - 1)])) != nil else { break }
                    failures += 1
                }
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    /// Reads one connection to its end; true when the view itself is over.
    private func follow<T: Decodable & Sendable>(
        _ path: String, isEnded: @Sendable (T) -> Bool, opened: inout Bool, to output: AsyncStream<ViewerEvent<T>>.Continuation
    ) async -> Bool {
        do {
            var request = try request(path + "/stream")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            let stream = try await streams.open(request)
            if stream.status == 404 {
                // Unknown or over: the body is the "ended" view.
                var body = Data()
                for try await chunk in stream.chunks { body.append(chunk) }
                output.yield(.update(try JSONDecoder().decode(T.self, from: body), receivedAtMs: clock.nowMs))
                return true
            }
            guard (200..<300).contains(stream.status) else { return false }
            output.yield(.connection(lost: false))
            opened = true
            var parser = SSEParser()
            for try await chunk in stream.chunks {
                for event in parser.feed(chunk) where event.name == "state" {
                    guard let view = try? JSONDecoder().decode(T.self, from: Data(event.data.utf8)) else { continue }
                    output.yield(.update(view, receivedAtMs: clock.nowMs))
                    if isEnded(view) { return true }
                }
            }
        } catch {}
        return false
    }

    private func fetch<T: Decodable>(_ path: String) async -> T? {
        guard let result = try? await send(path, "GET", headers: ["Cache-Control": "no-store"]),
              result.isSuccess || result.status == 404 else { return nil }
        return try? JSONDecoder().decode(T.self, from: result.data)
    }
}
