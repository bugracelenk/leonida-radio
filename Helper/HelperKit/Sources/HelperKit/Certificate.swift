import CryptoKit
import Foundation

/// The few pieces of DER a self-signed certificate is made of.
enum DER {
    static func element(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        var length: [UInt8] = []
        if body.count < 128 {
            length = [UInt8(body.count)]
        } else {
            var rest = body.count
            while rest > 0 {
                length.insert(UInt8(rest & 255), at: 0)
                rest >>= 8
            }
            length.insert(0x80 | UInt8(length.count), at: 0)
        }
        return [tag] + length + body
    }

    static func sequence(_ parts: [[UInt8]]) -> [UInt8] {
        element(0x30, parts.flatMap { $0 })
    }
}

/// A self-signed P-256 certificate. The iPad trusts it by its SHA-256 only, so the name and the dates are not checked
/// against anything.
enum Certificate {
    private static let ecdsaWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    private static let commonNameOID: [UInt8] = [0x55, 0x04, 0x03]

    static func selfSigned(key: P256.Signing.PrivateKey, commonName: String, now: Date = Date()) throws -> Data {
        let algorithm = DER.sequence([DER.element(0x06, ecdsaWithSHA256)])
        let name = distinguishedName(commonName)
        let version = DER.element(0xA0, DER.element(0x02, [2]))
        // a first byte of 0x01 keeps the integer positive and minimal whatever follows
        let serialBytes: [UInt8] = [0x01] + Array(try Secrets.random(15))
        let serial = DER.element(0x02, serialBytes)
        let notBefore = time(now.addingTimeInterval(-86_400))
        let notAfter = time(now.addingTimeInterval(20 * 365 * 86_400))
        let validity = DER.sequence([notBefore, notAfter])
        let publicKey = Array(key.publicKey.derRepresentation)
        let body = DER.sequence([version, serial, algorithm, name, validity, name, publicKey])
        let signature = try key.signature(for: Data(body)).derRepresentation
        let signatureBits: [UInt8] = [0] + Array(signature)
        let bitString = DER.element(0x03, signatureBits)
        return Data(DER.sequence([body, algorithm, bitString]))
    }

    private static func distinguishedName(_ commonName: String) -> [UInt8] {
        let type = DER.element(0x06, commonNameOID)
        let value = DER.element(0x0C, Array(commonName.utf8))
        let attribute = DER.sequence([type, value])
        return DER.sequence([DER.element(0x31, attribute)])
    }

    private static func time(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return DER.element(0x18, Array(formatter.string(from: date).utf8))
    }
}
