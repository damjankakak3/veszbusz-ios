import AuthenticationServices
import CryptoKit
import UIKit
import VeszBuszCore

/// Google's own sign-in page in a browser sheet: no SDK, only OAuth with PKCE.
@MainActor
final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var waiting: CheckedContinuation<URL?, any Error>?

    /// False when the rider closed the page.
    func run(_ account: Account, config: FirebaseConfig) async throws -> Bool {
        let verifier = Self.base64(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
        let state = UUID().uuidString
        var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        page.queryItems = [
            "client_id": config.clientId, "redirect_uri": config.redirectURI, "response_type": "code",
            "scope": "openid email profile", "state": state, "code_challenge_method": "S256",
            "code_challenge": Self.base64(Data(SHA256.hash(data: Data(verifier.utf8)))),
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let scheme = config.redirectURI.split(separator: ":").first, let url = page.url,
              let answer = try await open(url, scheme: String(scheme)) else { return false }

        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if value("error") == "access_denied" { return false }
        guard value("state") == state, let code = value("code") else {
            throw APIError.rejected("A Google nem fogadta el a belépést.")
        }
        try await account.signIn(code: code, verifier: verifier)
        return true
    }

    private func open(_ url: URL, scheme: String) async throws -> URL? {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { [weak self] answer, error in
                if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    self?.finish(.failure(error))
                } else {
                    self?.finish(.success(answer))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failure(APIError.rejected("Nem sikerült megnyitni a belépőoldalt."))) }
        }
    }

    /// A page that could not be opened may report twice.
    private func finish(_ result: Result<URL?, any Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}
