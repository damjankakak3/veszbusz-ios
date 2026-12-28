import Foundation

/// Small settings and cached blobs. UserDefaults in the app, memory in tests.
public protocol KeyValueStore: Sendable {
    func data(_ key: String) -> Data?
    func set(_ key: String, _ value: Data?)
}

extension KeyValueStore {
    public func value<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        data(key).flatMap { try? JSONDecoder().decode([T].self, from: $0).first }
    }

    /// Wrapped in an array: older decoders refuse a bare number or string.
    public func setValue<T: Encodable>(_ key: String, _ value: T?) {
        set(key, value.flatMap { try? JSONEncoder().encode([$0]) })
    }
}

public final class MemoryStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(_ key: String) -> Data? { lock.withLock { values[key] } }
    public func set(_ key: String, _ value: Data?) { lock.withLock { values[key] = value } }
}

public final class DefaultsStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func data(_ key: String) -> Data? { defaults.data(forKey: key) }

    public func set(_ key: String, _ value: Data?) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
