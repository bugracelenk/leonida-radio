import AppKit
import CoreImage.CIFilterBuiltins
import HelperKit
import Observation
import SwiftUI

/// The window with the QR code. The code lives only while the window is open.
@MainActor
final class PairingWindow: NSObject, NSWindowDelegate {
    private let helper: HelperService
    private var window: NSWindow?
    private var model: PairingModel?
    private var polling: Task<Void, Never>?

    init(helper: HelperService) {
        self.helper = helper
    }

    func show() {
        if let window, let model {
            if !model.isWaiting { model.newCode() }
            bringToFront(window)
            return
        }
        let model = PairingModel(helper: helper)
        model.newCode()
        let content = NSHostingController(rootView: PairingView(model: model))
        let window = NSWindow(contentViewController: content)
        window.title = "Pair iPad"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        // a menu bar app is not made the active one for asking, so its window would open behind the others; it also
        // has to stay visible while the iPad scans it
        window.level = .floating
        window.collectionBehavior = .moveToActiveSpace
        self.window = window
        self.model = model
        polling = Task {
            while !Task.isCancelled {
                model.poll()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        // its size first: centred at the size it has before the first layout, it ends up at the screen's edge
        window.setContentSize(content.view.fittingSize)
        window.center()
        bringToFront(window)
    }

    private func bringToFront(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        helper.codes.cancel()
        polling?.cancel()
        polling = nil
        window = nil
        model = nil
    }
}

@MainActor
@Observable
final class PairingModel {
    private(set) var checkCode = ""
    private(set) var image: CGImage?
    private(set) var status = PairingCodes.Status.idle

    @ObservationIgnored private let helper: HelperService

    init(helper: HelperService) {
        self.helper = helper
    }

    var isWaiting: Bool {
        if case .waiting = status { true } else { false }
    }

    func newCode() {
        let pairing = helper.startPairing()
        checkCode = pairing?.checkCode ?? ""
        image = pairing.flatMap { Self.qrCode($0.link) }
        status = pairing == nil ? .idle : helper.codes.status
    }

    func poll() {
        let new = helper.codes.status
        if new != status { status = new }
    }

    /// One pixel per module; the view scales it up without smoothing.
    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

private struct PairingView: View {
    let model: PairingModel

    var body: some View {
        VStack(spacing: 16) {
            switch model.status {
            case let .waiting(secondsLeft):
                Text("In Leonida Radio on the iPad, open Vehicle, tap Pair the Mac and scan this code.")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let image = model.image {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 280, height: 280)
                        .padding(16)
                        .background(.white)
                        .accessibilityLabel("Pairing QR code")
                }
                Text("Check code: \(model.checkCode)")
                    .font(.title3.monospaced())
                Text("Valid for \(secondsLeft / 60):\(String(format: "%02d", secondsLeft % 60))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            case .claimed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.green)
                Text("The iPad is paired. You can close this window.")
            case .expired:
                again("This code has expired.")
            case .dropped:
                again("This code was dropped after too many wrong tries.")
            case .idle:
                again("No code is active. Check that this Mac is on a local network.")
            }
        }
        .padding(24)
        .frame(width: 360)
    }

    @ViewBuilder private func again(_ text: String) -> some View {
        Text(text)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        Button("New Code") { model.newCode() }
    }
}
