// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation
import Synchronization

/// The one-time code in the QR link. It works once, for five minutes, and is dropped after ten wrong tries or when the
/// pairing window closes.
public final class PairingCodes: Sendable {
    public static let lifetime: TimeInterval = 300
    public static let maxFailures = 10

    public enum Status: Equatable, Sendable {
        case idle
        case waiting(secondsLeft: Int)
        case claimed
        case expired
        /// too many wrong codes
        case dropped
    }

    private struct State {
        var code: String?
        var expiresAt: TimeInterval = 0
        var failures = 0
        var ended = Status.idle
    }

    private let now: @Sendable () -> TimeInterval
    private let state = Mutex(State())

    public init(now: @escaping @Sendable () -> TimeInterval = monotonicSeconds) {
        self.now = now
    }

    /// A new code; the one before stops working.
    public func start() throws -> String {
        let code = Secrets.base64URL(try Secrets.random(16))
        let expiresAt = now() + Self.lifetime
        state.withLock { $0 = State(code: code, expiresAt: expiresAt) }
        return code
    }

    public func cancel() {
        state.withLock { $0 = State() }
    }

    /// True once, for the current unexpired code.
    public func claim(_ candidate: String?) -> Bool {
        let now = now()
        return state.withLock { state in
            guard let code = state.code, let candidate, !candidate.isEmpty else { return false }
            if now >= state.expiresAt {
                state.code = nil
                state.ended = .expired
                return false
            }
            guard Secrets.equal(candidate, code) else {
                state.failures += 1
                if state.failures >= Self.maxFailures {
                    state.code = nil
                    state.ended = .dropped
                }
                return false
            }
            state.code = nil
            state.ended = .claimed
            return true
        }
    }

    public var status: Status {
        let now = now()
        return state.withLock { state in
            guard state.code != nil else { return state.ended }
            let left = state.expiresAt - now
            return left > 0 ? .waiting(secondsLeft: Int(left.rounded(.up))) : .expired
        }
    }
}
