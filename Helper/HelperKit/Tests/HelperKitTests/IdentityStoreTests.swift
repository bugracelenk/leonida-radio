import Security
import XCTest
@testable import HelperKit

final class IdentityStoreTests: XCTestCase {
    private func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0
    }

    func testMadeOnceThenReused() throws {
        let directory = temporaryDirectory(self).appendingPathComponent("Leonida Helper")
        let store = IdentityStore(directory: directory)
        XCTAssertNil(store.current)
        let first = try store.load()
        XCTAssertEqual(mode(directory), 0o700)
        XCTAssertEqual(mode(store.file), 0o600)
        XCTAssertEqual(first.token.count, 43)
        XCTAssertEqual(first.fingerprint.count, 64)
        XCTAssertNotNil(SecCertificateCreateWithData(nil, first.certificate as CFData))
        XCTAssertNoThrow(try first.secIdentity())
        let again = try IdentityStore(directory: directory).load()
        XCTAssertEqual(again.token, first.token)
        XCTAssertEqual(again.certificate, first.certificate)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["identity.json"])
    }

    func testANewTokenKeepsTheCertificate() throws {
        let directory = temporaryDirectory(self)
        let store = IdentityStore(directory: directory)
        let first = try store.load()
        try store.rotateToken()
        XCTAssertNotEqual(store.current?.token, first.token)
        XCTAssertEqual(store.current?.certificate, first.certificate)
        XCTAssertEqual(mode(store.file), 0o600)
        XCTAssertEqual(try IdentityStore(directory: directory).load().token, store.current?.token)
    }

    func testADamagedFileIsNotReplaced() throws {
        let directory = temporaryDirectory(self)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("identity.json")
        for content in ["", "not json", #"{"version":1,"token":"x","privateKey":"","certificate":""}"#] {
            try Data(content.utf8).write(to: file)
            XCTAssertThrowsError(try IdentityStore(directory: directory).load()) {
                XCTAssertEqual($0 as? IdentityError, .damaged)
            }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), content)
        }
    }

    func testAnUnreadableFileIsNotReplaced() throws {
        let directory = temporaryDirectory(self)
        let first = try IdentityStore(directory: directory).load()
        let file = directory.appendingPathComponent("identity.json")
        let before = try Data(contentsOf: file)
        XCTAssertEqual(chmod(file.path, 0), 0)
        let store = IdentityStore(directory: directory)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? IdentityError, .unreadable) }
        XCTAssertThrowsError(try store.rotateToken())
        XCTAssertEqual(chmod(file.path, 0o600), 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(try store.load().token, first.token)
    }

    func testAKeyThatDoesNotFitTheCertificateIsRefused() throws {
        let one = temporaryDirectory(self), two = temporaryDirectory(self)
        _ = try IdentityStore(directory: one).load()
        _ = try IdentityStore(directory: two).load()
        var first = object(try Data(contentsOf: one.appendingPathComponent("identity.json")))
        let second = object(try Data(contentsOf: two.appendingPathComponent("identity.json")))
        first["privateKey"] = second["privateKey"]
        try JSONSerialization.data(withJSONObject: first).write(to: one.appendingPathComponent("identity.json"))
        XCTAssertThrowsError(try IdentityStore(directory: one).load())
    }
}
