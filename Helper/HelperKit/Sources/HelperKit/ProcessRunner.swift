import Foundation
import Synchronization

/// Runs a tool. It is killed when it takes longer than the timeout.
public enum ProcessRunner {
    /// The standard output, or nil when the tool cannot be started, fails or takes too long.
    public static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runNow(path, arguments, timeout: timeout))
            }
        }
    }

    private final class Finished: Sendable {
        let value = Mutex(false)
    }

    private static func runNow(_ path: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let pid = process.processIdentifier
        let finished = Finished()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            finished.value.withLock { if !$0 { _ = kill(pid, SIGKILL) } }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        finished.value.withLock { $0 = true }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
