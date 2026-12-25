import AuthenticationServices
import RadioKit
import UIKit

/// The Spotify sign-in in the system's sheet, in its private mode so no cookie is kept.
@MainActor
final class SignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static let callbackScheme = "leonidaradio"

    private let auth: SpotifyAuth
    private let clientID: String
    private var session: ASWebAuthenticationSession?
    private var open = false
    private var waiting: CheckedContinuation<URL, Error>?

    init(auth: SpotifyAuth, clientID: String) {
        self.auth = auth
        self.clientID = clientID
        super.init()
    }

    func connect() async -> SessionOutcome {
        // Spotify's client ids are 32 letters and digits; empty and the example's placeholder are not
        guard clientID.utf8.count == 32, clientID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return .failed("The Spotify client id is missing. Put it in Config/Local.xcconfig and build the app again.")
        }
        guard !open else { return .failed("The Spotify sign-in is already open") }
        open = true
        defer {
            open = false
            session = nil
        }
        do {
            let url = await auth.authorizeURL()
            try await auth.finish(callback: try await present(url))
            return .ok
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func present(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: Self.callbackScheme) { [weak self] callback, error in
                Task { @MainActor in
                    self?.finish(callback.map { .success($0) } ?? .failure(error ?? SpotifyAuthError.badCallback))
                }
            }
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failure(SpotifyAuthError.refused("The sign-in window could not be opened"))) }
        }
    }

    /// Answers once, whatever the system calls afterwards.
    private func finish(_ result: Result<URL, Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}
