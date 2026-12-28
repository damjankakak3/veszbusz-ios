import ActivityKit
import UIKit
import UserNotifications
import VeszBuszCore
import VeszBuszShared

/// Shows the running ride outside the app and lets the trackers reach the phone.
@MainActor
final class RidePresenter: TrackingPlatform {
    private let location: LocationService
    private let notifications: Notifications
    /// Fills in what only the app knows, like whether the ride is shared.
    var decorate: (RideDisplay) -> RideDisplay = { $0 }
    /// Told of every alert as well, for a rider who has turned notifications off.
    var onAlert: (TrackingAlert) -> Void = { _ in }
    /// Told whether something is being followed, whenever that may have changed.
    var onShow: (_ isFollowing: Bool) -> Void = { _ in }

    private var activity: Activity<RideActivityAttributes>?
    private var shown: RideDisplay?
    private var updates: Task<Void, Never>?
    /// Whether the location runs for a ride with a Live Activity, nil when it does not run.
    private var tracked: Bool?
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var graceEnd: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    /// Why a button on the card did nothing, for a moment.
    private var problem: String?
    private var problemEnd: Task<Void, Never>?

    init(location: LocationService, notifications: Notifications) {
        self.location = location
        self.notifications = notifications
        // From a run that was killed: nobody updates those any more.
        for old in Activity<RideActivityAttributes>.activities {
            Task { [id = old.id] in await Self.end(id) }
        }
    }

    var isInForeground: Bool { UIApplication.shared.applicationState != .background }

    func currentFix() async -> Fix? { await location.current() }

    func setHighRateLocation(_ enabled: Bool) { location.setTracking(shown != nil, highRate: enabled) }

    func show(_ display: RideDisplay?) {
        shown = display
        onShow(display.map { !$0.isOver } ?? false)
        guard let display else {
            if tracked != nil {
                holdOn()
                location.setTracking(false, hasLiveActivity: false)
            }
            tracked = nil
            endWatch()
            // "You may have missed your stop" stays until the next ride.
            notifications.withdraw(.approaching)
            return end()
        }
        defer { track() }
        if display.isOver { endWatch() } else { keepWatch() }
        var state = decorate(display)
        if let problem { state.detail = problem }
        let content = ActivityContent(
            state: state, staleDate: Date().addingTimeInterval(5 * 60), relevanceScore: 100
        )
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            // An unchanged ride still has to say that it is fresh.
            let ages = activity.content.staleDate.map { $0.timeIntervalSinceNow < 2 * 60 } ?? true
            guard activity.content.state != content.state || activity.activityState == .stale || ages else { return }
            enqueue { [id = activity.id] in await Self.update(id, content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            // Refused from the background; the next update in the foreground tries again.
            activity = try? Activity.request(attributes: RideActivityAttributes(), content: content)
        }
    }

    /// iOS may end the app in the middle of a ride, and then nobody says when to get off. A notification waits for that,
    /// and as long as the app lives it is put off again and again.
    private func keepWatch() {
        // Without the location the app stops with every locked screen, and the rider has been told so.
        guard watch == nil, location.isAllowed else { return }
        watch = Task {
            while !Task.isCancelled {
                notifications.withdraw(.lost)
                notifications.post(
                    .lost, title: "Leállt a követés", body: "Nyisd meg az appot, és folytasd, különben lehet, hogy nem jön időben a leszállásjelzés.", after: 5 * 60
                )
                // An unchanged card has to say that it is fresh, or iOS calls it old after five minutes.
                refresh()
                guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            }
        }
    }

    private func endWatch() {
        watch?.cancel()
        watch = nil
        notifications.withdraw(.lost)
    }

    /// What the phone was asked to say about a ride that is over for the rider.
    func forgetPlans() { notifications.withdraw(.approaching) }

    /// Back in the app without a ride: they can see for themselves.
    func cameForward() { if shown == nil { notifications.withdraw(.lost) } }

    /// On the card, for whoever pressed a button there.
    func say(_ text: String) {
        problem = text
        refresh()
        problemEnd?.cancel()
        problemEnd = Task {
            guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
            problem = nil
            refresh()
        }
    }

    /// Without the location the app is suspended at once in the background, but the end of a
    /// share and the finished ride still have to reach the server.
    private func holdOn() {
        guard grace == .invalid else { return }
        grace = UIApplication.shared.beginBackgroundTask { [weak self] in self?.letGo() }
        graceEnd = Task {
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            letGo()
        }
    }

    private func letGo() {
        guard grace != .invalid else { return }
        graceEnd?.cancel()
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    private func track() {
        let isLive = activity.map { $0.activityState == .active || $0.activityState == .stale } ?? false
        guard tracked != isLive else { return }
        tracked = isLive
        location.setTracking(true, hasLiveActivity: isLive)
    }

    /// Again with fresh extras, after sharing started or stopped.
    func refresh() { if let shown { show(shown) } }

    private func end() {
        guard let activity else { return }
        self.activity = nil
        enqueue { [id = activity.id] in await Self.end(id) }
    }

    // An activity cannot cross to another task, its id can.
    private nonisolated static func update(_ id: String, _ content: ActivityContent<RideDisplay>) async {
        await Activity<RideActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(_ id: String) async {
        await Activity<RideActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    /// One after the other, or an old state could land last.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        updates = Task { [updates] in
            await updates?.value
            await work()
        }
    }

    func alert(_ alert: TrackingAlert) {
        notifications.post(alert)
        onAlert(alert)
    }

    func planAlert(_ alert: TrackingAlert, at date: Date) { notifications.plan(alert, at: date) }
    func dropPlannedAlert() { notifications.dropPlanned() }

    func withdrawOffRoutineAlert() { notifications.withdraw(.offRoutine) }

    func withdrawStopAlerts() {
        notifications.withdraw(.approaching)
        notifications.withdraw(.missedStop)
    }
}
