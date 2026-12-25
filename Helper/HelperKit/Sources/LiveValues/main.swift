import Foundation
import HelperKit

// A one-off check, not part of the tests: prints the live Mac values as `GET /api/state` would give them, one frame per
// line every two seconds. `swift run LiveValues [frames]`. Reads only.
let frames = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 1
let monitor = SystemMonitor.live()
_ = await monitor.state()
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
for _ in 0..<max(1, frames) {
    // long enough for a new reading and, the first time, the ping
    try await Task.sleep(for: .seconds(2))
    print(String(decoding: try encoder.encode(await monitor.state()), as: UTF8.self))
    // a pipe would hold the lines back to the end
    fflush(stdout)
}
