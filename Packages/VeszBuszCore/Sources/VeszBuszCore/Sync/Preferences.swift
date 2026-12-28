import Foundation
import Observation

public enum ThemeMode: String, Codable, Sendable, CaseIterable { case system, light, dark }

/// The rider's settings, kept on the phone.
@MainActor @Observable
public final class Preferences {
    public var theme: ThemeMode { didSet { store.setValue("theme_mode", theme) } }
    public var onboardingDone: Bool { didSet { store.setValue("onboarding_completed", onboardingDone) } }
    public var shareIntroSkipped: Bool { didSet { store.setValue("share_intro_skipped", shareIntroSkipped) } }
    /// Has read that a Focus silences the alerts.
    public var focusHintSeen: Bool { didSet { store.setValue("focus_hint_seen", focusHintSeen) } }
    public var routinePlanMode: RoutinePlanMode { didSet { store.setValue("routine_plan_mode", routinePlanMode) } }
    public var routineListStyle: RoutineListStyle { didSet { store.setValue("routine_list_style", routineListStyle) } }

    /// Random, tells installs apart for the server. Nothing personal.
    @ObservationIgnored public let instanceId: String
    @ObservationIgnored private let store: any KeyValueStore

    public init(_ store: any KeyValueStore) {
        self.store = store
        theme = store.value("theme_mode") ?? .system
        onboardingDone = store.value("onboarding_completed") ?? false
        shareIntroSkipped = store.value("share_intro_skipped") ?? false
        focusHintSeen = store.value("focus_hint_seen") ?? false
        routinePlanMode = store.value("routine_plan_mode") ?? .standard
        routineListStyle = store.value("routine_list_style") ?? .allWays
        if let known: String = store.value("instance_id") {
            instanceId = known
        } else {
            instanceId = UUID().uuidString.lowercased()
            store.setValue("instance_id", instanceId)
        }
    }
}
