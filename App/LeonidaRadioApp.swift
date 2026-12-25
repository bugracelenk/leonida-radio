import RadioKit
import SwiftUI
import UIKit

@main
struct LeonidaRadioApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RadioScreen(model: model)
        }
    }
}

private struct RadioScreen: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        RadioWebView(bridge: model.bridge)
            .ignoresSafeArea()
            .background(Color.black.ignoresSafeArea())
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
            .fullScreenCover(isPresented: $model.pairingShown, onDismiss: model.pairingClosed) {
                PairingView(pair: model.pair(with:), close: { model.pairingShown = false })
                    .statusBarHidden(true)
                    .persistentSystemOverlays(.hidden)
            }
            // the screen stays on while the app is in front
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { UIApplication.shared.isIdleTimerDisabled = true }
                if phase == .background { UIApplication.shared.isIdleTimerDisabled = false }
            }
    }
}

/// The app's one set of clients and the bridge to the screen.
@MainActor
final class AppModel: ObservableObject, BridgeHost {
    let bridge: RadioBridge
    @Published var pairingShown = false

    private let mac: MacClient
    private let signIn: SignIn
    private var pairing: CheckedContinuation<SessionOutcome, Never>?
    private var paired = false

    init() {
        let clientID = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? ""
        let store = KeychainStore()
        let transport = URLSessionTransport()
        let auth = SpotifyAuth(clientID: clientID, store: store, transport: transport)
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        mac = MacClient(store: store, deviceID: Self.deviceID(), model: "iOS \(version) \(UIDevice.current.model)")
        signIn = SignIn(auth: auth, clientID: clientID)
        bridge = RadioBridge(auth: auth, spotify: SpotifyClient(auth: auth, transport: transport), mac: mac)
        bridge.host = self
    }

    /// Made once for this installation. It is no secret.
    private static func deviceID() -> String {
        let key = "deviceID"
        if let id = UserDefaults.standard.string(forKey: key), MacClient.isValidDeviceID(id) { return id }
        let id = MacClient.newDeviceID()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    func connect() async -> SessionOutcome { await signIn.connect() }

    /// Answered when the scanner has closed.
    func pair() async -> SessionOutcome {
        guard pairing == nil else { return .failed("The scanner is already open") }
        return await withCheckedContinuation { continuation in
            pairing = continuation
            paired = false
            pairingShown = true
        }
    }

    func pair(with link: PairLink) async throws {
        try await mac.pair(link: link)
        paired = true
    }

    func pairingClosed() {
        pairing?.resume(returning: paired ? .ok : .cancelled)
        pairing = nil
    }

    func openSpotify() async -> SessionOutcome {
        guard let url = URL(string: "spotify:"), await UIApplication.shared.open(url) else {
            return .failed("Spotify is not installed on this iPad")
        }
        return .ok
    }
}
