import Foundation
import Synchronization
import XCTest
@testable import HelperKit

/// A value shared with closures.
final class Box<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    var value: Value {
        get { mutex.withLock { $0 } }
        set { mutex.withLock { $0 = newValue } }
    }
    @discardableResult
    func update<Result: Sendable>(_ change: (inout sending Value) -> sending Result) -> Result {
        mutex.withLock { change(&$0) }
    }
}

func temporaryDirectory(_ test: XCTestCase) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("helperkit-\(UUID().uuidString)")
    test.addTeardownBlock {
        chmod(url.path, 0o700)
        try? FileManager.default.removeItem(at: url)
    }
    return url
}

func eventually(_ seconds: TimeInterval = 5, isolation: isolated (any Actor)? = #isolation,
                _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
    let end = monotonicSeconds() + seconds
    while monotonicSeconds() < end {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("it did not happen in \(seconds) s", file: file, line: line)
}

func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}
