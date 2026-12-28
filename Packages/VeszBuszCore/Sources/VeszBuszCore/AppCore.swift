import Foundation

/// The whole app without its screens, put together once at launch.
@MainActor
public final class AppCore {
    public let config: CoreConfig
    public let database: Database
    public let preferences: Preferences
    public let auth: FirebaseAuth
    public let account: Account
    public let backend: BackendClient
    public let stops: StopRepository
    public let vehicles: VehicleRepository
    public let trains: TrainRepository
    public let planner: PresetEvaluator
    public let pinnedRefresher: PinnedRoutineRefresher
    public let pins: PinnedRoutineStore
    public let ride: RideTracker
    public let routine: RoutineTracker
    public let share: LiveShare
    public let shareClient: ShareClient
    public let friends: Friends
    public let sync: SyncEngine
    public let heartbeat: ConfigHeartbeat

    /// - Parameters:
    ///   - databasePath: Nil keeps everything in memory.
    ///   - cacheFolder: For what can be downloaded again; nil keeps it in memory.
    ///   - secrets: Where the sign-in is kept.
    public init(
        config: CoreConfig, databasePath: String?, cacheFolder: URL? = nil, store: any KeyValueStore, secrets: any KeyValueStore,
        transport: any HTTPTransport = RetryingTransport(URLSessionTransport()), streams: any StreamTransport = URLSessionStreamTransport()
    ) throws {
        self.config = config
        if let databasePath {
            let (opened, isNew) = try Database.opening(databasePath)
            database = opened
            // The account has everything that was sent: read it from the beginning.
            if isNew { SyncEngine.forget(in: store) }
        } else {
            database = try Database(path: nil)
        }
        preferences = Preferences(store)
        auth = FirebaseAuth(config: config.firebase, transport: transport, secrets: secrets)
        account = Account(auth, isAvailable: config.firebase != nil)
        backend = BackendClient(config: config, transport: transport, tokens: auth)

        let futar = FutarClient(config: config, transport: transport)
        let railClient = ExtendedRailClient(transport: transport, url: store.value(ConfigHeartbeat.railKey))
        let rail = ExtendedRailRepository(client: railClient, store: store)
        stops = StopRepository(futar: futar, backend: backend, database: database, store: store, archiveFolder: cacheFolder)
        vehicles = VehicleRepository(futar: futar, rail: rail)
        trains = TrainRepository(futar: futar, rail: rail)

        let source = AppPresetSource(stops: stops, vehicles: vehicles)
        planner = PresetEvaluator(source: source)
        pinnedRefresher = PinnedRoutineRefresher(source: source)
        // A database that lives only in memory has no routines, and a pin without its routine is dropped.
        pins = PinnedRoutineStore(store: databasePath == nil ? MemoryStore() : store)
        ride = RideTracker(rides: vehicles, database: database)
        routine = RoutineTracker(
            tracker: ride, rides: vehicles, planner: planner, database: database, pins: pins,
            planMode: { [preferences] in preferences.routinePlanMode }
        )
        shareClient = ShareClient(config: config, transport: transport, streams: streams)
        // The key that ends a share is a secret. Earlier versions kept it among the settings.
        LiveShare.move(from: store, to: secrets)
        share = LiveShare(client: shareClient, tracker: ride, routine: routine, store: secrets)
        friends = Friends(backend: backend, account: account)
        // A database that lives only in memory must not move the saved cursors on.
        sync = SyncEngine(database: database, backend: backend, account: account, store: databasePath == nil ? MemoryStore() : store)
        heartbeat = ConfigHeartbeat(backend: backend, rail: railClient, preferences: preferences, store: store, account: account)
        sync.onClear = { [pins, friends] in
            pins.clear()
            friends.forget()
        }
    }

    /// Set after launch: the platform side needs the trackers first.
    public func connect(_ platform: any TrackingPlatform) {
        ride.platform = platform
        routine.platform = platform
    }
}
