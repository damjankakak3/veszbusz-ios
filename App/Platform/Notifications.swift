import UserNotifications
import VeszBuszCore

/// Local notifications of a ride and their buttons.
@MainActor
final class Notifications: NSObject {
    enum Kind: String { case approaching, missedStop, offRoutine, service, lost }
    enum Answer { case followOffRoutine, ignoreOffRoutine, openRide, openStop(id: String) }

    var onAnswer: (Answer) -> Void = { _ in }

    private static let follow = "follow", ignore = "ignore"

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Kind.offRoutine.rawValue,
                actions: [
                    UNNotificationAction(identifier: Self.follow, title: "Átváltás"),
                    UNNotificationAction(identifier: Self.ignore, title: "Nem"),
                ],
                intentIdentifiers: []
            ),
        ])
    }

    @discardableResult
    func authorize() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    nonisolated static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func post(_ alert: TrackingAlert) {
        let kind: Kind = switch alert {
        case .approaching, .getOff: .approaching
        // It stays when the ride is over a moment later.
        case .missedStop, .getOffHere: .missedStop
        case .ended: .lost
        case .offRoutine: .offRoutine
        }
        post(kind, title: alert.title, body: alert.body)
    }

    /// Under the name of the first word about the stop: whichever comes later takes the place of the other.
    func plan(_ alert: TrackingAlert, at date: Date) {
        post(.approaching, title: alert.title, body: alert.body, after: max(1, date.timeIntervalSinceNow))
    }

    func dropPlanned() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Kind.approaching.rawValue])
    }

    /// `quietly`: only on the lock screen, without a sound. `after`: in so many seconds, unless it is put off or withdrawn.
    func post(
        _ kind: Kind, id: String? = nil, title: String, body: String, stopId: String? = nil, quietly: Bool = false, after seconds: Double? = nil
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if quietly { content.interruptionLevel = .passive } else { content.sound = .default }
        content.categoryIdentifier = kind.rawValue
        content.threadIdentifier = kind == .service ? "service" : "ride"
        if let stopId { content.userInfo = ["stop": stopId] }
        let trigger = seconds.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        // Handed over at once, not from a task: a withdrawal right after it has to find it there.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id ?? kind.rawValue, content: content, trigger: trigger))
    }

    /// Word of trouble at `stops` that is over.
    nonisolated static func withdrawService(at stops: Set<String>, except current: Set<String>) async {
        let center = UNUserNotificationCenter.current(), kept = Set(current.map(serviceId))
        let over = await center.deliveredNotifications().map(\.request).filter { request in
            guard let stop = request.content.userInfo["stop"] as? String else { return false }
            return stops.contains(stop) && !kept.contains(request.identifier)
        }
        center.removeDeliveredNotifications(withIdentifiers: over.map(\.identifier))
    }

    nonisolated static func serviceId(_ alertId: String) -> String { "service-\(alertId)" }

    func withdraw(_ kind: Kind) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [kind.rawValue])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [kind.rawValue])
    }
}

extension Notifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The app is right here: nothing has stopped.
        done(notification.request.identifier == Kind.lost.rawValue ? [] : [.banner, .list, .sound])
    }

    /// Not the async variant: that one reports back from a background thread, and UIKit stops the app for it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler done: @escaping @Sendable () -> Void
    ) {
        let action = response.actionIdentifier
        let kind = Kind(rawValue: response.notification.request.content.categoryIdentifier)
        let stopId = response.notification.request.content.userInfo["stop"] as? String
        Task { @MainActor in
            defer { done() }
            switch (action, kind) {
            case (Self.follow, _): onAnswer(.followOffRoutine)
            case (Self.ignore, _): onAnswer(.ignoreOffRoutine)
            case (UNNotificationDefaultActionIdentifier, .service): if let stopId { onAnswer(.openStop(id: stopId)) }
            case (UNNotificationDefaultActionIdentifier, _): onAnswer(.openRide)
            default: break
            }
        }
    }
}
