import AppKit
import HelperKit
import Observation
import ServiceManagement

/// Starts the helper and keeps what the menu shows.
@MainActor
@Observable
final class AppModel {
    private static let port: UInt16 = 8770

    private(set) var status: HelperService.Status
    private(set) var lastSeenLine = "iPad not seen yet"
    private(set) var opensAtLogin = false

    @ObservationIgnored private let helper: HelperService
    @ObservationIgnored private let watcher: SpotifyWatcher
    @ObservationIgnored private let pairingWindow: PairingWindow
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var waking: NSObjectProtocol?
    @ObservationIgnored private var ticks = 0

    init() {
        var directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Leonida Helper")
        var port = Self.port
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let home = environment["HELPER_HOME"], !home.isEmpty { directory = URL(fileURLWithPath: home) }
        if let text = environment["HELPER_PORT"], let number = UInt16(text) { port = number }
        #endif

        let events = SpotifyEvents()
        let media = MediaSource(isRunning: { SpotifyEvents.isRunning() }, read: { await events.read() })
        let usage = ClaudeUsage(credentials: .live(), cache: directory.appendingPathComponent("usage.json"),
                                fetch: UsageTransport.fetch)
        let helper = HelperService(directory: directory, port: port, computerName: MacReadings.hostName(),
                                   media: media, system: .live(), usage: usage)
        self.helper = helper
        watcher = SpotifyWatcher(media: media)
        pairingWindow = PairingWindow(helper: helper)
        status = helper.status
        opensAtLogin = SMAppService.mainApp.status == .enabled

        // without this App Nap holds back the timers and answers of an app that is never in front
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Answering the paired iPad")
        waking = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in helper.wake() }
        helper.start()
        watcher.start()
        Task.detached { await usage.run() }
        Task { [weak self] in
            while let self {
                self.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    var isServing: Bool {
        if case .running = status.server { true } else { false }
    }

    var stateLine: String {
        if let problem = status.identityProblem { return problem }
        switch status.server {
        case let .running(port): return "Running on port \(port)"
        case .portTaken: return "The port is taken; trying again"
        case .failed: return "Not listening; trying again"
        case .starting, .stopped: return "Starting…"
        }
    }

    private func refresh() {
        // assigned only on a change, so an open menu is not rebuilt every second
        let new = helper.status
        if new != status { status = new }
        let line = Self.lastSeenLine(new.lastSeen)
        if line != lastSeenLine { lastSeenLine = line }
        // asking the system costs more than the rest, and the answer rarely changes
        ticks += 1
        if ticks % 10 == 0 { refreshLogin() }
    }

    private func refreshLogin() {
        let login = SMAppService.mainApp.status == .enabled
        if login != opensAtLogin { opensAtLogin = login }
    }

    private static func lastSeenLine(_ date: Date?) -> String {
        guard let date else { return "iPad not seen yet" }
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "iPad last seen just now" }
        if seconds < 3600 { return "iPad last seen \(Int(seconds / 60)) min ago" }
        return "iPad last seen \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    func pair() {
        pairingWindow.show()
    }

    func forget() {
        let alert = NSAlert()
        alert.messageText = "Forget all paired iPads?"
        alert.informativeText = "Every iPad has to scan a new QR code before it can read this Mac again."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try helper.forgetPairedDevices()
            refresh()
        } catch {
            show(error)
        }
    }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            show(error)
        }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refreshLogin()
    }

    func openAutomationSettings() {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func show(_ error: Error) {
        NSApp.activate()
        NSAlert(error: error).runModal()
    }
}
