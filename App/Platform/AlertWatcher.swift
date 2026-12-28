import BackgroundTasks
import Foundation
import VeszBuszCore

/// Looks for new trouble at the favourite stops now and then. Server push needs
/// a paid developer account, which a sideloaded app does not have.
@MainActor
final class AlertWatcher {
    nonisolated static let taskId = "com.dipa.veszbusz.alerts"
    private static let memoryKey = "alerts_memory"

    private let core: AppCore
    private let notifications: Notifications
    private let store: any KeyValueStore

    init(core: AppCore, notifications: Notifications, store: any KeyValueStore) {
        self.core = core
        self.notifications = notifications
        self.store = store
    }

    func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskId)
        request.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func check() async {
        schedule()
        guard await Notifications.status() == .authorized, let favorites = try? await core.database.favorites() else { return }
        let now = Date(), stops = favorites.filter { !isScheduledV2StopId($0.id) }
        var memory: DisruptionMemory = store.value(Self.memoryKey) ?? DisruptionMemory()
        var current: Set<String> = [], answered: Set<String> = []
        for id in memory.round(stops.map(\.id), size: 6, now: now) {
            guard let stop = stops.first(where: { $0.id == id }), let all = try? await core.stops.snapshot(id).alerts else { continue }
            let alerts = all.filter { $0.severity != .noImpact && StepFreeNotice.concerns($0.summary, stops: [stop.name]) }
            answered.insert(id)
            current.formUnion(alerts.map(\.id))
            let news = memory.news(at: id, alerts.map(\.id), now: now)
            // Before the next stop: iOS may end this at any time.
            store.setValue(Self.memoryKey, memory)
            for alert in alerts where news.contains(alert.id) {
                notifications.post(
                    .service, id: Notifications.serviceId(alert.id), title: stop.customName ?? stop.name, body: alert.summary, stopId: id,
                    quietly: DisruptionMemory.isNight(now)
                )
            }
        }
        store.setValue(Self.memoryKey, memory)
        await Notifications.withdrawService(at: answered, except: current)
    }
}
