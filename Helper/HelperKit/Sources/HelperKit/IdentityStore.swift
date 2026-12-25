import CryptoKit
import Foundation
import Security
import Synchronization

/// Who the helper is to an iPad: its token, key and certificate.
public struct Identity: Sendable {
    public let token: String
    let privateKey: Data
    public let certificate: Data

    /// SHA-256 of the certificate's DER, lower-case hex: what the iPad pins.
    public var fingerprint: String { Secrets.sha256Hex(certificate) }

    func secIdentity() throws -> SecIdentity {
        guard let certificate = SecCertificateCreateWithData(nil, certificate as CFData) else {
            throw IdentityError.damaged
        }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(privateKey as CFData, attributes as CFDictionary, nil),
              let identity = SecIdentityCreate(nil, certificate, key) else {
            throw IdentityError.damaged
        }
        return identity
    }
}

public enum IdentityError: Error, Equatable, LocalizedError {
    case unreadable
    case damaged
    case notWritten

    public var errorDescription: String? {
        switch self {
        case .unreadable: "The identity file cannot be read"
        case .damaged: "The identity file is damaged"
        case .notWritten: "The identity file cannot be written"
        }
    }
}

/// Keeps the identity in `identity.json`. Only a missing file makes a new identity: a file that is there but cannot be
/// read or understood is left alone, since replacing it would silently unpair every iPad.
public final class IdentityStore: Sendable {
    private struct Stored: Codable {
        var version = 1
        var token: String
        var privateKey: Data
        var certificate: Data
    }

    public let file: URL
    private let cached = Mutex<Identity?>(nil)

    public init(directory: URL) {
        file = directory.appendingPathComponent("identity.json")
    }

    /// The identity as last loaded, without touching the disk.
    public var current: Identity? { cached.withLock { $0 } }

    public func load() throws -> Identity {
        try cached.withLock { cached in
            if let cached { return cached }
            let identity = try readOrCreate()
            cached = identity
            return identity
        }
    }

    /// A new token, so every paired iPad is refused from now on. Key and certificate stay.
    public func rotateToken() throws {
        try cached.withLock { cached in
            let old = try cached ?? readOrCreate()
            let new = Identity(token: try Self.newToken(), privateKey: old.privateKey, certificate: old.certificate)
            do {
                try PrivateFile.write(try Self.encode(new), to: file)
            } catch {
                throw IdentityError.notWritten
            }
            cached = new
        }
    }

    private func readOrCreate() throws -> Identity {
        do {
            try PrivateFile.prepare(directory: file.deletingLastPathComponent())
        } catch {
            throw PrivateFile.exists(file) ? IdentityError.unreadable : IdentityError.notWritten
        }
        if !PrivateFile.exists(file) {
            do {
                let key = P256.Signing.PrivateKey()
                let new = Identity(token: try Self.newToken(), privateKey: key.x963Representation,
                                   certificate: try Certificate.selfSigned(key: key, commonName: "Leonida Helper"))
                // never over a file another start made in the meantime
                try PrivateFile.write(try Self.encode(new), to: file, replacing: false)
            } catch {
                throw IdentityError.notWritten
            }
        }
        return try read()
    }

    private func read() throws -> Identity {
        guard let data = try? Data(contentsOf: file) else { throw IdentityError.unreadable }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1,
              stored.token.utf8.count >= 32,
              let key = try? P256.Signing.PrivateKey(x963Representation: stored.privateKey),
              let certificate = SecCertificateCreateWithData(nil, stored.certificate as CFData),
              let publicKey = SecCertificateCopyKey(certificate),
              let external = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              external == key.publicKey.x963Representation else {
            throw IdentityError.damaged
        }
        chmod(file.path, 0o600)
        return Identity(token: stored.token, privateKey: stored.privateKey, certificate: stored.certificate)
    }

    private static func newToken() throws -> String {
        Secrets.base64URL(try Secrets.random(32))
    }

    private static func encode(_ identity: Identity) throws -> Data {
        try JSONEncoder().encode(Stored(token: identity.token, privateKey: identity.privateKey,
                                        certificate: identity.certificate))
    }
}
