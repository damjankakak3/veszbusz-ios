import Foundation

/// What `work` answers in that time, nil when it needs longer. It is not stopped: the next one to ask may find it done.
func within<Value: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> Value) async -> Value? {
    let (answers, answer) = AsyncStream.makeStream(of: Value?.self)
    Task { answer.yield(await work()) }
    let limit = Task { if (try? await Task.sleep(for: .seconds(seconds))) != nil { answer.yield(nil) } }
    defer { limit.cancel() }
    for await first in answers { return first }
    return nil
}

/// Runs one piece of work at a time, in the order asked. The work goes on when
/// its caller is cancelled.
@MainActor
final class Exclusive {
    private var running: Task<Void, Never>?

    func run<T: Sendable>(_ body: @escaping @MainActor () async -> T) async -> T {
        while let running { await running.value }
        let task = Task { await body() }
        running = Task { [weak self] in
            _ = await task.value
            // Cleared before anyone waiting goes on, so they see it free.
            self?.running = nil
        }
        return await task.value
    }
}
