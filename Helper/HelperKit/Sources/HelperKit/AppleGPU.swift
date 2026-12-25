// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation
import IOKit

public struct GPUReading: Equatable, Sendable {
    public var name: String
    public var util: Double
    /// system memory the GPU holds, in bytes
    public var memoryBytes: Double?

    public init(name: String, util: Double, memoryBytes: Double?) {
        self.name = name
        self.util = util
        self.memoryBytes = memoryBytes
    }
}

enum AppleGPU {
    /// The first IOAccelerator that reports its use.
    static func read() -> GPUReading? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: GPUReading?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard found == nil,
                  let statistics = property(entry, "PerformanceStatistics") as? [String: Any],
                  let util = statistics["Device Utilization %"] as? NSNumber else { continue }
            var name = property(entry, "model") as? String
            if name == nil, let data = property(entry, "model") as? Data {
                name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }
            found = GPUReading(name: name.flatMap { $0.isEmpty ? nil : $0 } ?? "Apple GPU", util: util.doubleValue,
                               memoryBytes: (statistics["Alloc system memory"] as? NSNumber)?.doubleValue)
        }
        return found
    }

    private static func property(_ entry: io_object_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
