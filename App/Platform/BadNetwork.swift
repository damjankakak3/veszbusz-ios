#if DEBUG
import Foundation
import VeszBuszCore

/// A poor network from the launch environment, to see how the screens bear it:
/// SIMCTL_CHILD_NET=slow:4 answers everything four seconds late,
/// off never answers, off:15 comes back after fifteen seconds.
struct BadNetwork: HTTPTransport {
    static let shared = ProcessInfo.processInfo.environment["NET"].flatMap { $0.isEmpty ? nil : BadNetwork($0) }

    private let base = RetryingTransport(URLSessionTransport())
    private let delay: Double
    private let onlineFrom: Date

    private init(_ text: String) {
        let parts = text.split(separator: ":"), seconds = parts.last.flatMap { Double($0) }
        let isSlow = parts.first == "slow"
        delay = isSlow ? seconds ?? 4 : 0
        onlineFrom = isSlow ? .distantPast : seconds.map { Date().addingTimeInterval($0) } ?? .distantFuture
    }

    var isOnline: Bool { Date() >= onlineFrom }

    func send(_ request: URLRequest) async throws -> HTTPResult {
        guard isOnline else { throw URLError(.notConnectedToInternet) }
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        return try await base.send(request)
    }
}
#endif
