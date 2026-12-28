import ActivityKit
import AppIntents
import VeszBuszCore

/// The running ride on the lock screen and in the Dynamic Island.
public struct RideActivityAttributes: ActivityAttributes {
    public typealias ContentState = RideDisplay

    public init() {}
}

/// What the buttons on the Live Activity ask of the app.
public enum RideAction: Sendable {
    case stop
    case boarded(tripId: String)
    case notBoarded
    case stopSharing
    case open(URL)
}

/// Live Activity buttons run in the app's process; the app answers here.
@MainActor
public enum RideActions {
    /// What a button asked for while the app was still starting.
    private static var waiting: [RideAction] = []

    public static var handler: (@MainActor (RideAction) async -> Void)? {
        didSet {
            guard let handler, !waiting.isEmpty else { return }
            let actions = waiting
            waiting = []
            Task { for action in actions { await handler(action) } }
        }
    }

    public static func send(_ action: RideAction) async {
        if let handler { await handler(action) } else { waiting.append(action) }
    }
}

public struct StopRideIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Követés leállítása"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await RideActions.send(.stop)
        return .result()
    }
}

public struct BoardedIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Felszálltam"
    public static let isDiscoverable = false

    @Parameter(title: "Járat") public var tripId: String

    public init() {}
    public init(tripId: String) { self.tripId = tripId }

    public func perform() async throws -> some IntentResult {
        await RideActions.send(.boarded(tripId: tripId))
        return .result()
    }
}

public struct NotBoardedIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Nem szálltam fel"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await RideActions.send(.notBoarded)
        return .result()
    }
}

public struct StopSharingIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Megosztás leállítása"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await RideActions.send(.stopSharing)
        return .result()
    }
}

/// From Control Center: opens the app and looks for the ride at once.
public struct DetectRideIntent: AppIntent {
    public static let title: LocalizedStringResource = "Melyik járat ez?"
    public static let description = IntentDescription("Megkeresi a járatot, és elindítja a követését.")
    public static let openAppWhenRun = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        await RideActions.send(.open(AppURL.detect))
        return .result()
    }
}

/// From Control Center: the board of the first favourite.
public struct OpenFirstStopIntent: AppIntent {
    public static let title: LocalizedStringResource = "Első kedvenc megálló megnyitása"
    public static let openAppWhenRun = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        await RideActions.send(.open(SharedContainer.favorites.first.map(AppURL.stop) ?? AppURL.home))
        return .result()
    }
}

/// Lets the app and the widgets find the intents in this package.
public struct SharedIntents: AppIntentsPackage {}
