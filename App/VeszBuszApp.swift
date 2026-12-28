import SwiftUI
import VeszBuszCore
import VeszBuszShared

@main
struct VeszBuszApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        let app = app
        // Sendable, or Swift stops the app when iOS 27 asks for the window off the main thread.
        WindowGroup { @Sendable in AppWindow(app: app) }
        .onChange(of: phase, initial: true) {
            app.phaseChanged(phase)
            app.core.preferences.theme.apply()
        }
        .backgroundTask(.appRefresh(AlertWatcher.taskId)) { await app.alerts.check() }
    }
}

private struct AppWindow: View {
    let app: AppModel

    nonisolated init(app: AppModel) { self.app = app }

    var body: some View {
        // Every "3 perc" on screen counts down from this one clock.
        TimelineView(.periodic(from: .now, by: 5)) { timeline in
            RootView()
                .environment(\.now, timeline.date)
        }
        .environment(app)
        .tint(.brand)
        .onChange(of: app.core.preferences.theme, initial: true) { _, theme in theme.apply() }
        .onOpenURL { app.open($0) }
        #if DEBUG
        .task { await DebugTour.run(app) }
        #endif
    }
}

extension EnvironmentValues {
    @Entry var now = Date()
}

extension ThemeMode {
    /// On the windows themselves: `preferredColorScheme(nil)` leaves an open
    /// sheet in the colours it had.
    @MainActor func apply() {
        let style: UIUserInterfaceStyle = self == .system ? .unspecified : self == .dark ? .dark : .light
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}
