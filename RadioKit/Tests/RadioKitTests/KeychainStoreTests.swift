import Security
import XCTest
@testable import RadioKit

// The real Keychain is not written from tests: only what the app would ask it for is checked.
final class KeychainStoreTests: XCTestCase {
    func testItemsStayOnThisDeviceAndOutOfICloud() {
        let store = KeychainStore()
        let item = store.attributes("spotify.auth", Data("x".utf8))
        XCTAssertEqual(item[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(item[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(item[kSecAttrService as String] as? String, "com.bugracelenk.leonidaradio")
        XCTAssertEqual(item[kSecAttrAccount as String] as? String, "spotify.auth")
    }

    func testTheMemoryStoreWritesReadsAndDeletes() throws {
        let store = MemorySecretStore()
        XCTAssertNil(store.read("a"))
        try store.write("a", Data("1".utf8))
        XCTAssertEqual(store.read("a"), Data("1".utf8))
        try store.write("a", nil)
        XCTAssertNil(store.read("a"))
    }
}
