import Foundation

/// Asks our server now and then where the extended rail source lives.
@MainActor
public final class ConfigHeartbeat {
    private let backend: BackendClient
    private let rail: ExtendedRailClient
    private let preferences: Preferences
    private let store: any KeyValueStore
    private let account: Account
    private let clock: TrackerClock
    private var loop: Task<Void, Never>?

    /// The last known address, so trains need not wait for our server.
    static let railKey = "rail_url"

    init(backend: BackendClient, rail: ExtendedRailClient, preferences: Preferences, store: any KeyValueStore, account: Account, clock: TrackerClock = .system) {
        self.backend = backend
        self.rail = rail
        self.preferences = preferences
        self.store = store
        self.account = account
        self.clock = clock
    }

    /// While the app is in front. The first ask is soon: trains wait for it.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var wait = 0
            while let self, (try? await self.clock.sleep(wait)) != nil {
                await self.fetch()
                wait = 5 * 60_000
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func fetch() async {
        // A failed ask keeps the last known address.
        guard let config = try? await backend.remoteConfig(instanceId: preferences.instanceId, signedIn: account.isSignedIn) else { return }
        await rail.update(config.api2)
        store.setValue(Self.railKey, config.api2)
    }
}
