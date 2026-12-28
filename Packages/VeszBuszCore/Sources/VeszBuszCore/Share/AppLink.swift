import Foundation

/// What a link opens in the app.
public enum AppLink: Hashable, Sendable {
    /// Someone's trip.
    case share(token: String)
    case group(token: String)
    case groupInvite(GroupInvite)

    private static let hosts: Set<String> = ["vezbusz.xtn.hu", "veszbusz.xtn.hu"]
    private static let scheme = "veszbusz"

    private static func isToken(_ text: String) -> Bool { text.matches("^[A-Za-z0-9]{12}$") }
    private static func isJoinKey(_ text: String) -> Bool { text.matches("^[A-Za-z0-9_-]{43}$") }

    /// "https://vezbusz.xtn.hu/s/…" and the same as "veszbusz://s/…". A
    /// sideloaded app cannot claim web links, so those arrive pasted.
    public init?(_ url: URL) {
        var path = url.pathComponents.filter { $0 != "/" }
        if url.scheme?.lowercased() == Self.scheme {
            if let host = url.host { path.insert(host, at: 0) }
            // "veszbusz://vezbusz.xtn.hu/s/…"
            if let first = path.first, Self.hosts.contains(first) { path.removeFirst() }
        } else {
            guard url.scheme?.lowercased() == "https", Self.hosts.contains(url.host?.lowercased() ?? "") else { return nil }
        }
        guard path.count == 2, Self.isToken(path[1]) else { return nil }
        switch path[0] {
        case "s": self = .share(token: path[1])
        case "g": self = .group(token: path[1])
        case "join":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String, max: Int) -> String? {
                query.first { $0.name == name }?.value?.trimmed.nonBlank.map { String($0.prefix(max)) }
            }
            guard let key = value("key", max: 43), Self.isJoinKey(key) else { return nil }
            self = .groupInvite(GroupInvite(
                groupToken: path[1], joinKey: key, fromName: value("from", max: 60) ?? "", route: value("route", max: 16),
                final: value("final", max: 120)
            ))
        default: return nil
        }
    }

    /// The first usable link in pasted text.
    public init?(pasted text: String) {
        let found = text.split(whereSeparator: \.isWhitespace).lazy
            .compactMap { URL(string: String($0)) }.compactMap { AppLink($0) }.first
        guard let found else { return nil }
        self = found
    }
}

public struct GroupInvite: Hashable, Sendable {
    public var groupToken: String
    public var joinKey: String
    public var fromName: String = ""
    public var route: String? = nil
    public var final: String? = nil

    /// Opens the invite in the app of whoever gets it.
    public var url: URL? {
        var parts = URLComponents()
        parts.scheme = "veszbusz"
        parts.host = "join"
        parts.path = "/" + groupToken
        parts.queryItems = [("key", joinKey), ("from", fromName), ("route", route ?? ""), ("final", final ?? "")]
            .filter { !$0.1.isEmpty }.map { URLQueryItem(name: $0.0, value: $0.1) }
        return parts.url
    }
}
