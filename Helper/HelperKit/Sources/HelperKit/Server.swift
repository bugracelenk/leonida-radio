import Foundation
import Network
import Security

/// The HTTPS listener. Everything it holds is touched on its own serial queue only.
public final class Server: @unchecked Sendable {
    public struct Limits: Sendable {
        public var connections = 32
        /// for a whole request to arrive, and for an answer to be taken
        public var request: TimeInterval = 10
        public var idle: TimeInterval = 60
        public var retry: TimeInterval = 10

        public init() {}
    }

    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(port: Int)
        /// tried again after `Limits.retry`
        case portTaken
        case failed
    }

    private let queue = DispatchQueue(label: "leonida.helper.server")
    private let port: UInt16
    private let identity: SecIdentity
    private let router: Router
    private let limits: Limits
    private let loopbackOnly: Bool
    private let onState: @Sendable (State) -> Void

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    /// goes up with every listener and every stop, so late callbacks and retries are ignored
    private var generation = 0

    /// `port` 0 takes a free one. `loopbackOnly` is for tests.
    public init(port: UInt16, identity: SecIdentity, router: Router, limits: Limits = Limits(),
                loopbackOnly: Bool = false, onState: @escaping @Sendable (State) -> Void) {
        self.port = port
        self.identity = identity
        self.router = router
        self.limits = limits
        self.loopbackOnly = loopbackOnly
        self.onState = onState
    }

    public func start() {
        queue.async { self.listen() }
    }

    public func stop() {
        queue.async {
            self.tearDown()
            self.onState(.stopped)
        }
    }

    /// A new listener, for after a sleep. Connections are dropped; the iPad makes new ones.
    public func restart() {
        queue.async {
            self.tearDown()
            self.onState(.starting)
            let generation = self.generation
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                if generation == self.generation { self.listen() }
            }
        }
    }

    private func tearDown() {
        generation += 1
        listener?.cancel()
        listener = nil
        for connection in Array(connections.values) { connection.close() }
    }

    private func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        return NWParameters(tls: tls)
    }

    private func listen() {
        generation += 1
        let generation = generation
        listener?.cancel()
        onState(.starting)
        do {
            let parameters = parameters()
            let wanted = NWEndpoint.Port(rawValue: port) ?? .any
            let listener: NWListener
            if loopbackOnly {
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: wanted)
                listener = try NWListener(using: parameters)
            } else {
                listener = try NWListener(using: parameters, on: wanted)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, generation == self.generation else { return }
                switch state {
                case .ready:
                    self.onState(.running(port: Int(listener?.port?.rawValue ?? self.port)))
                case let .failed(error), let .waiting(error):
                    self.retry(after: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            self.listener = listener
            listener.start(queue: queue)
        } catch let error as NWError {
            retry(after: error)
        } catch {
            retry(after: nil)
        }
    }

    private func retry(after error: NWError?) {
        generation += 1
        let generation = generation
        listener?.cancel()
        listener = nil
        if case let .posix(code) = error, code == .EADDRINUSE {
            onState(.portTaken)
        } else {
            onState(.failed)
        }
        queue.asyncAfter(deadline: .now() + limits.retry) {
            if generation == self.generation { self.listen() }
        }
    }

    private func accept(_ nw: NWConnection) {
        let peer = Peer(endpoint: nw.endpoint)
        guard peer.isAllowed, connections.count < limits.connections else {
            nw.cancel()
            return
        }
        let connection = Connection(nw, peer: peer, router: router, limits: limits, queue: queue) { [weak self] closed in
            self?.connections[ObjectIdentifier(closed)] = nil
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }
}

/// One client. Requests are answered one after the other, in the order they came.
private final class Connection: @unchecked Sendable {
    private let nw: NWConnection
    private let peer: Peer
    private let router: Router
    private let limits: Server.Limits
    private let queue: DispatchQueue
    private let onClose: (Connection) -> Void
    private var parser = HTTPParser()
    private var deadline: DispatchWorkItem?
    private var idle = false
    private var ended = false
    private var closed = false

    init(_ nw: NWConnection, peer: Peer, router: Router, limits: Server.Limits, queue: DispatchQueue,
         onClose: @escaping (Connection) -> Void) {
        self.nw = nw
        self.peer = peer
        self.router = router
        self.limits = limits
        self.queue = queue
        self.onClose = onClose
    }

    func start() {
        // covers the TLS handshake and the first request
        arm(limits.request)
        nw.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        nw.start(queue: queue)
        receive()
    }

    func close() {
        guard !closed else { return }
        closed = true
        deadline?.cancel()
        deadline = nil
        nw.stateUpdateHandler = nil
        nw.cancel()
        onClose(self)
    }

    private func arm(_ seconds: TimeInterval) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.close() }
        deadline = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func receive() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                // the first byte of the next request: from here it has the short time to arrive, however it trickles
                if self.idle {
                    self.idle = false
                    self.arm(self.limits.request)
                }
                self.parser.feed(data)
            }
            if error != nil {
                self.close()
                return
            }
            self.ended = self.ended || isComplete
            self.process()
        }
    }

    private func process() {
        switch parser.next() {
        case .needMore:
            if ended { close() } else { receive() }
        case let .request(request):
            deadline?.cancel()
            Task { [self] in
                let response = await router.handle(request, from: peer)
                queue.async { self.send(response, keepAlive: request.keepAlive) }
            }
        case .malformed:
            send(.error(400), keepAlive: false)
        case let .bodyTooLarge(method, path):
            send(router.refuseOversize(method: method, path: path), keepAlive: false)
        }
    }

    private func send(_ response: HTTPResponse, keepAlive: Bool) {
        guard !closed else { return }
        arm(limits.request)
        let context: NWConnection.ContentContext = keepAlive ? .defaultMessage : .finalMessage
        nw.send(content: response.serialized(keepAlive: keepAlive), contentContext: context, isComplete: true,
                completion: .contentProcessed { [weak self] error in
            guard let self, !self.closed else { return }
            guard error == nil, keepAlive else {
                self.close()
                return
            }
            if self.parser.hasBufferedBytes {
                self.arm(self.limits.request)
            } else {
                self.idle = true
                self.arm(self.limits.idle)
            }
            self.process()
        })
    }
}
