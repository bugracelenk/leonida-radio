import Foundation

/// The link to Leonida Helper on the one paired Mac. The token and the certificate pin live only here.
///
/// It has its own actor and sessions, so Spotify never waits for the Mac.
public actor MacClient {
    public enum State: String, Sendable { case none, ok, offline, refused }

    public static let pinnedSessions: SessionFactory = { PinnedSession(pin: $0, timeout: $1) }
    static let storeKey = "mac.pairing"
    private static let paths: Set<String> = ["/media", "/state", "/quotas"]

    private let store: SecretStore
    private let factory: SessionFactory
    private let now: @Sendable () -> Date

    private var mac: PairedMac?
    private var last = State.ok
    private var session: (any PinnedTransport)?
    private var lastHost: String?
    /// Goes up when another pairing replaces this one.
    private var generation = 0
    private var inFlight: [String: (generation: Int, task: Task<BridgeReply, Never>)] = [:]

    public init(store: SecretStore,
                session factory: @escaping SessionFactory = MacClient.pinnedSessions,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.factory = factory
        self.now = now
        self.mac = store.read(Self.storeKey).flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
    }

    /// What the last request found; `ok` until one has been made.
    public var state: State { mac == nil ? .none : last }
    public var name: String? { mac?.name }

    public func pair(link: PairLink) async throws {
        let paired = try await PairingService(session: factory).claim(link: link)
        try store.write(Self.storeKey, JSONEncoder().encode(paired))
        generation += 1
        session?.invalidate()
        session = nil
        lastHost = nil
        mac = paired
        last = .ok
    }

    /// `path` is "/media", "/state" or "/quotas". The Mac's answer is passed on unchanged.
    public func get(_ path: String) async -> BridgeReply {
        guard Self.paths.contains(path) else { return .json(["error": "not allowed"], status: 403) }
        // a poll that comes while the same one still waits shares its answer
        if let running = inFlight[path], running.generation == generation { return await running.task.value }
        let started = generation
        let task = Task { await self.fetch(path, generation: started) }
        inFlight[path] = (started, task)
        return await task.value
    }

    private func fetch(_ path: String, generation started: Int) async -> BridgeReply {
        defer { if inFlight[path]?.generation == started { inFlight[path] = nil } }
        guard let mac else { return .json(["error": "The Mac is not paired", "code": "mac-none"], status: 404) }
        let pinned = session ?? factory(mac.fingerprint, 3)
        session = pinned
        var hosts = mac.hosts
        if let lastHost { hosts = [lastHost] + hosts.filter { $0 != lastHost } }

        var wrongCertificate = false
        for host in hosts {
            guard generation == started, let url = URL(string: "https://\(host):\(mac.port)/api\(path)") else { break }
            var request = URLRequest(url: url)
            request.timeoutInterval = 3
            request.setValue("Bearer \(mac.token)", forHTTPHeaderField: "Authorization")
            let mismatches = pinned.certificateMismatches
            guard let (data, response) = try? await pinned.send(request) else {
                if pinned.certificateMismatches > mismatches { wrongCertificate = true }
                continue
            }
            guard generation == started else { break }
            lastHost = host
            let status = response.statusCode
            if status == 401 || status == 403 { return refused() }
            last = .ok
            if (300..<400).contains(status) { return .json(["error": "unexpected response"], status: 502) }
            return BridgeReply(status: status, body: data)
        }
        if generation == started {
            // no address answered properly and one had another certificate: the helper may have made a new one, and
            // only pairing again gets out of that
            if wrongCertificate { return refused() }
            last = .offline
        }
        return .json(["error": "The Mac is not reachable", "code": "mac-offline"], status: 503)
    }

    private func refused() -> BridgeReply {
        last = .refused
        return .json(["error": "The Mac refused the pairing; pair it again", "code": "mac-refused"], status: 403)
    }
}
