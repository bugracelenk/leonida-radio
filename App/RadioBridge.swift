import Foundation
import RadioKit
import WebKit

/// How a session request ended: `{ ok, cancelled?, error? }` in docs/bridge-contract.md.
enum SessionOutcome: Equatable {
    case ok
    case cancelled
    case failed(String)
}

/// The session requests that need the app: a sheet, the camera, another app.
@MainActor
protocol BridgeHost: AnyObject {
    func connect() async -> SessionOutcome
    func pair() async -> SessionOutcome
    func openSpotify() async -> SessionOutcome
}

/// Answers the screen's `radio` messages (docs/bridge-contract.md). Only the app's own page in the main frame, with the
/// key put there at document start, gets past `BridgePolicy`. No token is ever part of an answer, and nothing is logged.
///
/// Every message has its own task and only suspends while it waits, so a slow request holds back no other.
///
/// No UIKit: a macOS harness talks to this same code.
@MainActor
final class RadioBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let messageName = "radio"

    private let key = UUID().uuidString
    private let auth: SpotifyAuth
    private let spotify: SpotifyClient
    private let mac: MacClient
    weak var host: BridgeHost?

    init(auth: SpotifyAuth, spotify: SpotifyClient, mac: MacClient) {
        self.auth = auth
        self.spotify = spotify
        self.mac = mac
        super.init()
    }

    func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: "window.__radioKey = '\(key)';",
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addScriptMessageHandler(self, contentWorld: .page, name: Self.messageName)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let body = message.body as? [String: Any]
        let origin = message.frameInfo.securityOrigin
        guard let method = body?["method"] as? String, let path = body?["path"] as? String,
              let route = BridgePolicy.route(
                method: method, path: path, key: body?["key"] as? String ?? "", expectedKey: key,
                isMainFrame: message.frameInfo.isMainFrame && origin.`protocol` == PageSchemeHandler.scheme
                    && origin.host == PageSchemeHandler.host)
        else {
            replyHandler(Self.message(Self.json(["error": "forbidden"], status: 403)), nil)
            return
        }
        Task { replyHandler(Self.message(await self.answer(route)), nil) }
    }

    private func answer(_ route: BridgeRoute) async -> BridgeReply {
        switch route {
        case .session: return await session()
        case .connect: return Self.outcome(await host?.connect())
        case .pair: return Self.outcome(await host?.pair())
        case .openSpotify: return Self.outcome(await host?.openSpotify())
        case let .spotifyState(fresh): return await spotify.state(fresh: fresh)
        case let .spotifyLibrary(view, id, page): return await spotify.library(view: view, id: id, page: page)
        case .spotifyDevices: return await spotify.devices()
        case let .spotifyAction(action, query): return await spotify.act(action, query: query)
        case let .mac(path): return await mac.get(path)
        }
    }

    private func session() async -> BridgeReply {
        let status = await auth.status
        let state = await mac.state
        let name = await mac.name
        return Self.json(["spotify": status.rawValue,
                          "mac": ["state": state.rawValue, "name": name.map { $0 as Any } ?? NSNull()]])
    }

    private static func outcome(_ outcome: SessionOutcome?) -> BridgeReply {
        switch outcome {
        case .ok: return json(["ok": true])
        case .cancelled: return json(["ok": false, "cancelled": true])
        case let .failed(reason): return json(["ok": false, "error": reason])
        case nil: return json(["ok": false, "error": "The app is not ready"])
        }
    }

    private static func json(_ value: [String: Any], status: Int = 200) -> BridgeReply {
        BridgeReply(status: status, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8))
    }

    /// What `postMessage` resolves to on the page.
    private static func message(_ reply: BridgeReply) -> [String: Any] {
        ["status": reply.status, "body": String(decoding: reply.body, as: UTF8.self)]
    }
}
