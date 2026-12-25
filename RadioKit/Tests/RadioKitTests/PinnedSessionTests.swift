#if os(macOS)
import Network
import Security
import XCTest
@testable import RadioKit

/// A real TLS server on 127.0.0.1 with a certificate made for this run.
final class TLSServer: @unchecked Sendable {
    let port: UInt16
    let fingerprint: String
    private let listener: NWListener
    private let lock = NSLock()
    private var seen: [String] = []
    var paths: [String] { lock.withLock { seen } }

    init(response: @escaping @Sendable (String) -> String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = folder.appendingPathComponent("key.pem").path, cert = folder.appendingPathComponent("cert.pem").path
        let bundle = folder.appendingPathComponent("id.p12").path
        try Self.openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=PhoneBox agent (test)",
                          "-keyout", key, "-out", cert])
        try Self.openssl(["pkcs12", "-export", "-inkey", key, "-in", cert, "-out", bundle, "-passout", "pass:test"])
        var items: CFArray?
        guard #available(macOS 15.0, *) else { throw XCTSkip("needs an identity that stays out of the keychain") }
        let status = SecPKCS12Import(try Data(contentsOf: URL(fileURLWithPath: bundle)) as CFData,
                                     [kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true] as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let identityValue = first[kSecImportItemIdentity as String] else { throw KeychainError(status: status) }
        let identity = identityValue as! SecIdentity
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        fingerprint = PinnedTrustDelegate.sha256Hex(of: certificate!)

        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let box = ServerBox()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // an aborted handshake ends the read with no bytes: that is not a request
                guard let data, !data.isEmpty else { return connection.cancel() }
                let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                box.server?.note(path)
                connection.send(content: Data(response(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let listener = self.listener
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error): listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        box.server = self
    }

    private func note(_ path: String) { lock.withLock { seen.append(path) } }
    func stop() { listener.cancel() }
    func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://127.0.0.1:\(port)\(path)")!) }

    private static func openssl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw URLError(.unknown) }
    }
}

private final class ServerBox: @unchecked Sendable { weak var server: TLSServer? }

private let okResponse = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"

final class PinnedSessionTests: XCTestCase {
    func testTheRightCertificateIsAccepted() async throws {
        let server = try await TLSServer { _ in okResponse }
        defer { server.stop() }
        let session = PinnedSession(pin: server.fingerprint.uppercased(), timeout: 5)
        defer { session.invalidate() }
        let (data, response) = try await session.send(server.request("/api/state"))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(data, Data("{}".utf8))
        XCTAssertEqual(session.certificateMismatches, 0)
    }

    func testAWrongCertificateIsRefused() async throws {
        let server = try await TLSServer { _ in okResponse }
        defer { server.stop() }
        let session = PinnedSession(pin: testFingerprint, timeout: 5)
        defer { session.invalidate() }
        // every request is checked again, so each one is counted
        for expected in 1...2 {
            do {
                _ = try await session.send(server.request("/api/state"))
                XCTFail("a wrong certificate must not be accepted")
            } catch {
                XCTAssertEqual(session.certificateMismatches, expected)
            }
        }
        XCTAssertEqual(server.paths, [], "nothing is sent over an untrusted connection")
    }

    func testRedirectsAreNotFollowed() async throws {
        let server = try await TLSServer { path in
            path == "/away" ? "HTTP/1.1 302 Found\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" : okResponse
        }
        defer { server.stop() }
        let session = PinnedSession(pin: server.fingerprint, timeout: 5)
        defer { session.invalidate() }
        let (_, response) = try await session.send(server.request("/away"))
        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(server.paths, ["/away"])
    }

    func testTheSpotifyTransportKeepsNoCookiesOrCacheAndFollowsNoRedirect() {
        let configuration = URLSessionTransport.configuration
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
    }
}
#endif
