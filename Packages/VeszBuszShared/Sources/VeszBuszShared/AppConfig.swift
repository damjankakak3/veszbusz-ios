import Foundation
import VeszBuszCore

extension CoreConfig {
    /// The keys come from the generated Secrets.swift.
    public static let app = CoreConfig(
        bkkKey: Secrets.bkkKey, clientKey: Secrets.clientKey,
        firebase: Secrets.firebaseKey.isEmpty || Secrets.googleClientId.isEmpty ? nil : FirebaseConfig(
            apiKey: Secrets.firebaseKey, clientId: Secrets.googleClientId, bundleId: "com.dipa.veszbusz"
        ),
        appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )
}

/// What the widgets may read of the app. Sideloading tools rename the group or
/// drop it, so it is looked up, and the widgets cope without it.
public enum SharedContainer {
    private static let group = "group.com.dipa.veszbusz"
    private static let favoritesKey = "favorites"

    public static let store: DefaultsStore? = {
        let renamed = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        return (renamed + [group]).lazy
            .filter { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
            .compactMap { UserDefaults(suiteName: $0) }
            .first.map(DefaultsStore.init)
    }()

    public static var favorites: [TransitStop] {
        get { store?.value(favoritesKey) ?? [] }
        set { store?.setValue(favoritesKey, newValue) }
    }
}

/// Links the widgets and notifications open the app with.
public enum AppURL {
    public static func stop(_ stop: TransitStop) -> URL {
        var parts = URLComponents()
        parts.scheme = "veszbusz"
        parts.host = "stop"
        parts.queryItems = [URLQueryItem(name: "id", value: stop.id), URLQueryItem(name: "name", value: stop.name)]
        return parts.url ?? home
    }

    public static let home = URL(string: "veszbusz://home")!
    public static let ride = URL(string: "veszbusz://ride")!
    public static let detect = URL(string: "veszbusz://detect")!

    public static func stopId(_ url: URL) -> (id: String, name: String?)? {
        guard url.scheme == "veszbusz", url.host() == "stop",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value else { return nil }
        return (id, items.first { $0.name == "name" }?.value)
    }
}
