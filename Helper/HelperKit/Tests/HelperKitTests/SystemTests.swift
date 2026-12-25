import XCTest
@testable import HelperKit

final class SystemTests: XCTestCase {
    private func readings(busy: UInt32, idle: UInt32, received: UInt64, sent: UInt64, extra: UInt64? = nil) -> Readings {
        var network = ["en0": InterfaceCounters(received: received, sent: sent)]
        if let extra { network["en1"] = InterfaceCounters(received: extra, sent: extra) }
        return Readings(cpu: CPUTicks(user: busy, system: 0, idle: idle, nice: 0), network: network)
    }

    func testRatesNeedTwoReadingsAndSkipAGap() {
        var meter = RateMeter()
        XCTAssertEqual(meter.add(readings(busy: 0, idle: 0, received: 1000, sent: 500), at: 10), .init())
        XCTAssertEqual(meter.add(readings(busy: 25, idle: 75, received: 5000, sent: 1500, extra: 1_000_000), at: 12),
                       .init(cpu: 25, down: 2000, up: 500))
        // asleep for an hour: no spike, the reading is only the new base
        XCTAssertEqual(meter.add(readings(busy: 30, idle: 80, received: 9_000_000, sent: 9_000_000), at: 3612), .init())
        XCTAssertEqual(meter.add(readings(busy: 40, idle: 80, received: 9_000_200, sent: 9_000_000), at: 3614),
                       .init(cpu: 100, down: 100, up: 0))
        // counters that started over
        XCTAssertEqual(meter.add(readings(busy: 40, idle: 90, received: 10, sent: 10), at: 3616), .init(cpu: 0, down: 0, up: 0))
    }

    func testTicksWrap() {
        var meter = RateMeter()
        _ = meter.add(Readings(cpu: CPUTicks(user: .max - 4, system: 0, idle: 0, nice: 0)), at: 1)
        XCTAssertEqual(meter.add(Readings(cpu: CPUTicks(user: 5, system: 0, idle: 10, nice: 0)), at: 3).cpu, 50)
    }

    func testWhatIsCounted() {
        XCTAssertTrue(MacReadings.isCounted(name: "en0", type: 6))
        XCTAssertTrue(MacReadings.isCounted(name: "en1", type: 0x47))
        for name in ["utun3", "awdl0", "llw0", "bridge100", "vmenet0"] { XCTAssertFalse(MacReadings.isCounted(name: name, type: 6)) }
        XCTAssertFalse(MacReadings.isCounted(name: "lo0", type: 0x18))
        XCTAssertFalse(MacReadings.isCounted(name: "gif0", type: 0x37))
    }

    func testUsedMemory() {
        XCTAssertEqual(MacReadings.usedPages(internalPages: 100, purgeable: 10, active: 7, wired: 20, compressed: 5), 115)
        XCTAssertEqual(MacReadings.usedPages(internalPages: 0, purgeable: 10, active: 7, wired: 20, compressed: 5), 32)
    }

    func testTheSensorRule() {
        XCTAssertTrue(["Tp01", "Te05", "Ts0D"].allSatisfy(AppleSMC.isCPUKey))
        XCTAssertFalse(["Ts0P", "Tg0f", "TB0T", "Tp1"].contains(where: AppleSMC.isCPUKey))
        XCTAssertTrue(AppleSMC.isGPUKey("Tg0f"))
        XCTAssertEqual(AppleSMC.average([nil, 0, 9, 60, 70.25, 200]), 65.1)
        XCTAssertNil(AppleSMC.average([nil, 5]))
    }

    func testAMissingReadingLeavesTheOthers() async {
        let monitor = SystemMonitor(
            host: "Mac", cpuName: "Chip",
            read: { Readings(memory: MemoryReading(usedBytes: 8 * 1073741824, totalBytes: 16 * 1073741824),
                             gpu: GPUReading(name: "G", util: 7, memoryBytes: 1073741824), gpuTemperature: 50) },
            ping: { 14.6 })
        var frame = await monitor.state()
        XCTAssertNil(frame.pc.cpu)
        XCTAssertNil(frame.pc.cpuTemp)
        XCTAssertNil(frame.pc.netDownBps)
        XCTAssertEqual(frame.pc.ramUsedGb, 8)
        XCTAssertEqual(frame.pc.gpu, StateFrame.GPU(name: "G", util: 7, temp: 50, power: nil, vramUsed: 1, vramTotal: 16))
        await eventually {
            frame = await monitor.state()
            return frame.ping.ms == 15
        }
        XCTAssertEqual(frame.pc.seq, 1, "no reading for each request")
    }

    func testPingLine() {
        XCTAssertEqual(Ping.milliseconds("64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=14.210 ms\n"), 14.21)
        XCTAssertNil(Ping.milliseconds("1 packets transmitted, 0 packets received, 100.0% packet loss"))
    }

    func testAToolIsKilledAtItsTimeout() async {
        let started = monotonicSeconds()
        let slow = await ProcessRunner.run("/bin/sleep", ["30"], timeout: 0.3)
        XCTAssertNil(slow)
        XCTAssertLessThan(monotonicSeconds() - started, 5)
        let ok = await ProcessRunner.run("/bin/echo", ["hi"], timeout: 5)
        XCTAssertEqual(ok, "hi\n")
        let failed = await ProcessRunner.run("/usr/bin/false", [], timeout: 5)
        XCTAssertNil(failed)
    }
}
