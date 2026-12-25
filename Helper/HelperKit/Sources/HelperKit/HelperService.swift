import Foundation
import Synchronization

/// Everything behind the menu: identity, server, pairing and the three sources.
public final class HelperService: Sendable {
    public struct Status: Equatable, Sendable {
        public var server: Server.State
        public var identityProblem: String?
        public var lastSeen: Date?
        public var automationDenied: Bool
    }

    public struct Pairing: Equatable, Sendable {
        public var link: String
        public var checkCode: String
    }

    private struct State {
        var server: Server?
        var serverState = Server.State.stopped
        var port = 0
        var identityProblem: String?
        var lastSeen: Date?
        var stopped = false
    }

    public let media: MediaSource
    public let codes: PairingCodes
    private let identities: IdentityStore
    private let system: SystemMonitor
    private let usage: ClaudeUsage
    private let port: UInt16
    private let computerName: String
    private let addresses: @Sendable () -> [String]
    private let limits: Server.Limits
    private let loopbackOnly: Bool
    private let state = Mutex(State())

    public init(directory: URL, port: UInt16, computerName: String, media: MediaSource, system: SystemMonitor,
                usage: ClaudeUsage, codes: PairingCodes = PairingCodes(),
                addresses: @escaping @Sendable () -> [String] = { Addresses.current() },
                limits: Server.Limits = Server.Limits(), loopbackOnly: Bool = false) {
        identities = IdentityStore(directory: directory)
        self.port = port
        self.computerName = computerName
        self.media = media
        self.system = system
        self.usage = usage
        self.codes = codes
        self.addresses = addresses
        self.limits = limits
        self.loopbackOnly = loopbackOnly
    }

    /// Loads the identity and starts listening. While the identity has a problem it tries again, and nothing is served.
    public func start() {
        state.withLock { $0.stopped = false }
        serve()
    }

    private func serve() {
        if state.withLock({ $0.server != nil || $0.stopped }) { return }
        do {
            let identity = try identities.load()
            let server = Server(port: port, identity: try identity.secIdentity(), router: router(), limits: limits,
                                loopbackOnly: loopbackOnly) { [weak self] new in
                self?.state.withLock {
                    $0.serverState = new
                    if case let .running(port) = new { $0.port = port }
                }
            }
            let added = state.withLock { state in
                if state.server != nil || state.stopped { return false }
                state.server = server
                state.identityProblem = nil
                return true
            }
            if added { server.start() }
        } catch {
            state.withLock { $0.identityProblem = (error as? IdentityError)?.errorDescription ?? "The identity cannot be used" }
            let retry = limits.retry
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(retry))
                self?.serve()
            }
        }
    }

    public func stop() {
        state.withLock { state in
            state.stopped = true
            defer { state.server = nil }
            return state.server
        }?.stop()
    }

    public func wake() {
        state.withLock { $0.server }?.restart()
    }

    public var status: Status {
        let denied = media.automationDenied
        return state.withLock {
            Status(server: $0.serverState, identityProblem: $0.identityProblem, lastSeen: $0.lastSeen,
                   automationDenied: denied)
        }
    }

    /// A new code and its link, or nil while nothing is being served.
    public func startPairing() -> Pairing? {
        guard case let .running(port) = state.withLock({ $0.serverState }), let identity = identities.current else { return nil }
        let hosts = addresses()
        guard !hosts.isEmpty, let code = try? codes.start() else { return nil }
        return Pairing(link: PairingLink.make(computer: computerName, fingerprint: identity.fingerprint, port: port,
                                              hosts: hosts, code: code),
                       checkCode: PairingLink.checkCode(for: identity.fingerprint))
    }

    public func forgetPairedDevices() throws {
        codes.cancel()
        try identities.rotateToken()
        state.withLock { $0.lastSeen = nil }
    }

    private func router() -> Router {
        Router(.init(
            token: { [identities] in identities.current?.token },
            claim: { [weak self] code in self?.claim(code) },
            media: { [media] in media.asked() },
            state: { [system] in await system.state() },
            quotas: { [usage] in await usage.ask() },
            seen: { [weak self] in self?.state.withLock { $0.lastSeen = Date() } }))
    }

    private func claim(_ code: String?) -> PairAnswer? {
        guard codes.claim(code), let identity = identities.current else { return nil }
        let port = state.withLock { $0.port }
        return PairAnswer(pc: computerName, port: port, token: identity.token, fingerprint: identity.fingerprint,
                          hosts: addresses())
    }
}
