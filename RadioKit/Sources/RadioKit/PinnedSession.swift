// Ported from PhoneBox (Networking/PinnedSession.swift), MIT licence: see LICENSE-PhoneBox.
import CryptoKit
import Foundation
import Security

/// A transport that trusts one certificate.
public protocol PinnedTransport: HTTPTransport {
    /// Goes up each time a wrong certificate is refused. A request compares it before and after, so requests that
    /// share the session cannot clear each other's finding.
    var certificateMismatches: Int { get }
    func invalidate()
}

/// Makes the transport for one certificate fingerprint and timeout in seconds.
public typealias SessionFactory = @Sendable (_ pin: String, _ timeout: TimeInterval) -> any PinnedTransport

/// Evaluates the agent's self-signed TLS certificate by its SHA-256 pin and nothing else.
///
/// The agent's certificate is self-signed with `CN=PhoneBox agent (<computer>)`, so the normal host-name and
/// CA checks can never pass. Identity is the certificate from the pairing link: if the leaf certificate's
/// SHA-256 does not match the pin, the connection is cancelled. There is no fallback to the system trust store
/// and no host-name override that would accept another certificate. Redirects are never followed.
final class PinnedTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let pin: String
    private let lock = NSLock()
    private var mismatches = 0

    init(pin: String) {
        self.pin = pin.lowercased()
        super.init()
    }

    var certificateMismatches: Int { lock.withLock { mismatches } }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard Self.sha256Hex(of: leaf) == pin else {
            lock.withLock { mismatches += 1 }
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// SHA-256 over the certificate's DER encoding, lower-case hex: the same value the agent puts in the QR code.
    static func sha256Hex(of certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
    }
}

/// A URLSession that trusts exactly one certificate. Sessions are kept alive for connection reuse and
/// invalidated by the owner when the paired computer goes away.
public final class PinnedSession: PinnedTransport {
    private let delegate: PinnedTrustDelegate
    private let session: URLSession

    public init(pin: String, timeout: TimeInterval) {
        let delegate = PinnedTrustDelegate(pin: pin)
        let configuration = URLSessionTransport.configuration
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public var certificateMismatches: Int { delegate.certificateMismatches }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }
}
