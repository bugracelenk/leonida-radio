// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
// The key rule comes from macmon (MIT, github.com/vladkens/macmon).
import Foundation
import IOKit

/// CPU and GPU temperature of an Apple silicon Mac, from the System Management Controller without root: the average of
/// the "Tp", "Te" and "Ts" float keys (not "Ts*P", which do not follow the load) is the CPU, of the "Tg" keys the GPU.
/// Not thread safe.
final class AppleSMC {
    private static let structSize = 80
    private static let readKey: UInt8 = 5, readIndex: UInt8 = 8, readKeyInfo: UInt8 = 9
    private static let floatType: UInt32 = 0x666C_7420 // "flt "
    private static let maxKeys: UInt32 = 4096

    private var connection: io_connect_t = 0
    private var cpuKeys: [UInt32] = []
    private var gpuKeys: [UInt32] = []

    /// Nil where there is no SMC or no temperature key.
    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, task_self_trap(), 0, &connection) == KERN_SUCCESS, connection != 0 else { return nil }
        findKeys()
        if cpuKeys.isEmpty && gpuKeys.isEmpty { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// Nil when no key answers at all: then the connection is gone and is to be opened again.
    func read() -> (cpu: Double?, gpu: Double?)? {
        let cpu = cpuKeys.map(float), gpu = gpuKeys.map(float)
        if (cpu + gpu).allSatisfy({ $0 == nil }) { return nil }
        return (Self.average(cpu), Self.average(gpu))
    }

    static func isCPUKey(_ name: String) -> Bool {
        name.count == 4 && (name.hasPrefix("Tp") || name.hasPrefix("Te") || (name.hasPrefix("Ts") && !name.hasSuffix("P")))
    }

    static func isGPUKey(_ name: String) -> Bool { name.count == 4 && name.hasPrefix("Tg") }

    /// Average of the readings a die can give: a sensor that is off reads 0 or a few degrees.
    static func average(_ values: [Double?]) -> Double? {
        let valid = values.compactMap { $0 }.filter { $0.isFinite && $0 > 10 && $0 <= 150 }
        guard !valid.isEmpty else { return nil }
        return (valid.reduce(0, +) / Double(valid.count) * 10).rounded() / 10
    }

    private func findKeys() {
        guard let data = raw(0x234B_4559), data.count == 4 else { return } // "#KEY", big endian
        let count = data.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        for index in 0..<min(count, Self.maxKeys) {
            var input = [UInt8](repeating: 0, count: Self.structSize)
            input[42] = Self.readIndex
            Self.put(index, into: &input, at: 44)
            guard let output = call(input) else { continue }
            let key = Self.word(output, 0)
            let name = String(decoding: withUnsafeBytes(of: key.bigEndian) { Array($0) }, as: UTF8.self)
            let isCPU = Self.isCPUKey(name)
            guard isCPU || Self.isGPUKey(name), float(key) != nil else { continue }
            if isCPU { cpuKeys.append(key) } else { gpuKeys.append(key) }
        }
    }

    private func float(_ key: UInt32) -> Double? {
        guard let data = raw(key, type: Self.floatType), data.count == 4 else { return nil }
        return Double(Float(bitPattern: Self.word(data, 0)))
    }

    /// One key's bytes; with `type`, only a key of that data type.
    private func raw(_ key: UInt32, type: UInt32? = nil) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        Self.put(key, into: &input, at: 0)
        input[42] = Self.readKeyInfo
        guard let info = call(input), info[40] == 0 else { return nil }
        let size = Self.word(info, 28)
        guard size > 0, size <= 32, type == nil || type == Self.word(info, 32) else { return nil }
        input[42] = Self.readKey
        Self.put(size, into: &input, at: 28)
        guard let output = call(input), output[40] == 0 else { return nil }
        return Array(output[48..<(48 + Int(size))])
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var size = Self.structSize
        let result = IOConnectCallStructMethod(connection, 2 /* kSMCHandleYPCEvent */, input, Self.structSize, &output, &size)
        return result == KERN_SUCCESS ? output : nil
    }

    private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
    }

    private static func put(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        for i in 0..<4 { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
}
