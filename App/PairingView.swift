import AVFoundation
import CoreText
import RadioKit
import SwiftUI
import UIKit

/// Pairing with the Mac: scan Leonida Helper's QR code, compare the check code, pair.
struct PairingView: View {
    let pair: (PairLink) async throws -> Void
    let close: () -> Void

    private enum Step: Equatable {
        case starting
        case scanning
        case noCamera(denied: Bool)
        case confirm(PairLink)
        case pairing(PairLink)
        case failed(PairLink, message: String, sameCode: Bool)
    }

    @State private var step = Step.starting
    @State private var wrongCode = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !busy {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Color.black.opacity(0.6)))
                        .padding(20)
                }
                .accessibilityLabel("Close")
            }
        }
        .foregroundStyle(.white)
        .task { await askForCamera() }
    }

    private var busy: Bool { if case .pairing = step { return true } else { return false } }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .starting:
            EmptyView()
        case .scanning:
            scanner
        case let .noCamera(denied):
            panel {
                title(denied ? "Camera access is off" : "No camera available")
                if denied {
                    message("Leonida Radio needs the camera to scan the pairing code. Allow it in Settings.")
                    button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
        case let .confirm(link), let .pairing(link):
            panel {
                title("Pair with this computer?")
                Text(link.computerName).font(.radio(34, .semiBold))
                Text(link.checkCode).font(.system(size: 40, weight: .bold, design: .monospaced)).foregroundStyle(Color.accent)
                message("This must match the code shown next to the QR code on the Mac. If it does not, close this.")
                if busy {
                    ProgressView().tint(.accent).controlSize(.large)
                    message("Pairing…")
                } else {
                    button("Pair") { start(link) }
                }
            }
        case let .failed(link, text, sameCode):
            panel {
                title("Pairing failed")
                message(text)
                button("Try again") {
                    if sameCode { start(link) } else { step = .scanning }
                }
            }
        }
    }

    private var scanner: some View {
        ZStack(alignment: .bottom) {
            QRScannerView(onCode: scanned).ignoresSafeArea()
            VStack(spacing: 10) {
                if wrongCode {
                    Text("That is not a pairing code from the Mac").font(.radio(24, .bold)).foregroundStyle(Color.accent)
                }
                Text("Open Leonida Helper in the Mac\u{2019}s menu bar, choose \u{201C}Pair iPad\u{201D}, and scan its code.")
                    .font(.radio(24, .semiBold))
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.72)))
            .padding(24)
        }
        // the message about a wrong code goes away by itself
        .task(id: wrongCode) {
            guard wrongCode else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { wrongCode = false }
        }
    }

    /// True when the code was taken, which ends the scan.
    private func scanned(_ code: String) -> Bool {
        guard let link = PairLink(urlString: code) else {
            wrongCode = true
            return false
        }
        wrongCode = false
        step = .confirm(link)
        return true
    }

    private func askForCamera() async {
        guard step == .starting else { return }
        guard AVCaptureDevice.default(for: .video) != nil else {
            step = .noCamera(denied: false)
            return
        }
        step = await AVCaptureDevice.requestAccess(for: .video) ? .scanning : .noCamera(denied: true)
    }

    private func start(_ link: PairLink) {
        step = .pairing(link)
        Task {
            do {
                try await pair(link)
                close()
            } catch {
                // a code works once: after these, only a new one helps
                let sameCode: Bool
                switch error as? PairingError {
                case .codeRejected, .wrongCertificate, .malformedAnswer: sameCode = false
                default: sameCode = true
                }
                step = .failed(link, message: error.localizedDescription, sameCode: sameCode)
            }
        }
    }

    private func panel(@ViewBuilder _ rows: () -> some View) -> some View {
        // no scroll view: every step fits the smallest iPad, and a tap must land on the button where it is drawn
        VStack(spacing: 22, content: rows)
            .frame(maxWidth: 620)
            .padding(24)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.radio(46, .bold)).multilineTextAlignment(.center)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.radio(23, .regular)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.radio(26, .bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 44)
                .padding(.vertical, 12)
                .background(Capsule().fill(Color.accent))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private extension Color {
    /// The radio's pink (web/radio/widget.css).
    static let accent = Color(red: 0xF0 / 255, green: 0xA3 / 255, blue: 0xC8 / 255)
}

private extension Font {
    enum RadioWeight: String { case regular = "Regular", semiBold = "SemiBold", bold = "Bold" }

    /// Barlow Condensed from the screen's own files; the system font if one is not there.
    static func radio(_ size: CGFloat, _ weight: RadioWeight) -> Font {
        let name = "BarlowCondensed-\(weight.rawValue)"
        if UIFont(name: name, size: size) == nil,
           let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "web/fonts") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return .custom(name, size: size)
    }
}
