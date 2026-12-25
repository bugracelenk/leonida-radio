// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation

/// The kernel's running CPU tick counters. They wrap.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public struct MemoryReading: Equatable, Sendable {
    public var usedBytes: Double, totalBytes: Double

    public init(usedBytes: Double, totalBytes: Double) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
    }
}

public struct InterfaceCounters: Equatable, Sendable {
    public var received: UInt64, sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }
}

/// One look at the Mac. Each part stands alone: what cannot be read is nil.
public struct Readings: Equatable, Sendable {
    public var cpu: CPUTicks?
    public var memory: MemoryReading?
    public var network: [String: InterfaceCounters]?
    public var gpu: GPUReading?
    public var cpuTemperature: Double?
    public var gpuTemperature: Double?

    public init(cpu: CPUTicks? = nil, memory: MemoryReading? = nil, network: [String: InterfaceCounters]? = nil,
                gpu: GPUReading? = nil, cpuTemperature: Double? = nil, gpuTemperature: Double? = nil) {
        self.cpu = cpu
        self.memory = memory
        self.network = network
        self.gpu = gpu
        self.cpuTemperature = cpuTemperature
        self.gpuTemperature = gpuTemperature
    }
}

public enum MacReadings {
    private static let host = mach_host_self()

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    /// Used memory as the agent counts it: app memory, wired and compressed.
    static func memory() -> MemoryReading? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }
        let pages = usedPages(internalPages: info.internal_page_count, purgeable: info.purgeable_count,
                              active: info.active_count, wired: info.wire_count, compressed: info.compressor_page_count)
        return MemoryReading(usedBytes: pages * Double(pageSize),
                             totalBytes: Double(ProcessInfo.processInfo.physicalMemory))
    }

    static func usedPages(internalPages: UInt32, purgeable: UInt32, active: UInt32, wired: UInt32, compressed: UInt32) -> Double {
        let app = internalPages > 0 ? max(0, Double(internalPages) - Double(purgeable)) : Double(active)
        return app + Double(wired) + Double(compressed)
    }

    /// Whether an interface's traffic is counted: Ethernet and Wi-Fi ports only. Tunnels (Tailscale, VPN) and virtual
    /// machine ports are left out because their traffic crosses a real port too and would count twice.
    static func isCounted(name: String, type: UInt8) -> Bool {
        guard type == 0x06 || type == 0x07 || type == 0x47 else { return false } // ether, 802.3, 802.11
        return !["utun", "awdl", "llw", "bridge", "vmenet", "docker", "veth", "br-", "virbr"].contains { name.hasPrefix($0) }
    }

    /// The 64-bit byte counters of the counted interfaces that are up.
    static func network() -> [String: InterfaceCounters]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        length += length / 4 // an interface may appear in between
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var counters: [String: InterfaceCounters] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + 4 <= length {
                let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, offset + size <= length else { break }
                defer { offset += size }
                guard bytes[offset + 3] == UInt8(RTM_IFINFO2), size >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard message.ifm_flags & IFF_UP != 0 else { continue }
                var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(message.ifm_index), &nameBuffer) != nil else { continue }
                let name = String(decoding: nameBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                guard isCounted(name: name, type: message.ifm_data.ifi_type) else { continue }
                counters[name] = InterfaceCounters(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes)
            }
        }
        return counters
    }

    public static func cpuName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return "CPU" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "CPU" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// The computer's short host name, as the agent gives it.
    public static func hostName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "Mac" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return name.split(separator: ".").first.map(String.init) ?? "Mac"
    }
}

/// Reads everything, keeping the SMC connection. Not thread safe: `SystemMonitor` calls it on its own queue.
final class MacProbe: @unchecked Sendable {
    /// opened by the first reading: finding the keys takes many IOKit calls, too many for the main thread
    private var smc: AppleSMC?
    private var openedAt = -TimeInterval.infinity

    func read() -> Readings {
        var temperatures = smc?.read()
        // the connection can be lost over a sleep; a Mac without sensors is not searched every time
        if temperatures == nil, smc != nil || monotonicSeconds() - openedAt > 60 {
            openedAt = monotonicSeconds()
            smc = AppleSMC()
            temperatures = smc?.read()
        }
        return Readings(cpu: MacReadings.cpuTicks(), memory: MacReadings.memory(), network: MacReadings.network(),
                        gpu: AppleGPU.read(), cpuTemperature: temperatures?.cpu, gpuTemperature: temperatures?.gpu)
    }
}
