import UIKit
import VeszBuszCore
import VeszBuszShared

/// What a long press on the app's icon offers: finding the ride, and the first favourites.
@MainActor
enum QuickActions {
    private static let link = "link"

    static func update(_ favorites: [TransitStop]) {
        let detect = UIApplicationShortcutItem(
            type: "detect", localizedTitle: "Melyik járat ez?", localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "location.magnifyingglass"), userInfo: info(AppURL.detect)
        )
        // iOS shows four at most.
        UIApplication.shared.shortcutItems = [detect] + favorites.prefix(3).map { stop in
            UIApplicationShortcutItem(
                type: "stop", localizedTitle: stop.title, localizedSubtitle: stop.detail,
                icon: UIApplicationShortcutIcon(systemImageName: "star"), userInfo: info(AppURL.stop(stop))
            )
        }
    }

    private static func info(_ url: URL) -> [String: any NSSecureCoding] { [link: url.absoluteString as NSString] }

    /// False for one this version no longer knows.
    @discardableResult
    static func open(_ item: UIApplicationShortcutItem) -> Bool {
        guard let text = item.userInfo?[link] as? String, let url = URL(string: text) else { return false }
        Task { await RideActions.send(.open(url)) }
        return true
    }
}

/// SwiftUI has no way of its own to hear about the icon's menu.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // The app was not running: the choice comes with the first scene.
        if let item = options.shortcutItem { QuickActions.open(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(QuickActions.open(shortcutItem))
    }
}
