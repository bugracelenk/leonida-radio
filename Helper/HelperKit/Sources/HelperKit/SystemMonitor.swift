import Foundation

/// The state frame of `GET /api/state`, with the fields the screen uses.
public struct StateFrame: Codable, Equatable, Sendable {
    public struct GPU: Codable, Equatable, Sendable {
        public var name: String
        public var util: Double
        @Nullable public var temp: Double?
        @Nullable public var power: Double?
        @Nullable public var vramUsed: Double?
        @Nullable public var vramTotal: Double?
        public var vendor = "apple"
        public var integrated = true
    }

    public struct PC: Codable, Equatable, Sendable {
        @Nullable public var cpu: Double?
        public var cpuName: String
        @Nullable public var cpuTemp: Double?
        @Nullable public var cpuPower: Double?
        @Nullable public var ramUsedGb: Double?
        @Nullable public var ramTotalGb: Double?
        @Nullable public var netDownBps: Double?
        @Nullable public var netUpBps: Double?
        public var seq: Int
        @Nullable public var gpu: GPU?
    }

    public struct PingValue: Codable, Equatable, Sendable {
        public var host: String
        @Nullable public var ms: Double?
    }

    public var host: String
    public var ts: Int64
    public var pc: PC
    public var ping: PingValue
}

/// Reads the Mac every two seconds and pings every five, only while somebody asked in the last thirty.
public final class SystemMonitor: @unchecked Sendable {
    private static let interval: TimeInterval = 2
    private static let idleAfter: TimeInterval = 30
    private static let pingEvery: TimeInterval = 5

    private let queue = DispatchQueue(label: "leonida.helper.system", qos: .utility)
    private let host: String
    private let cpuName: String
    private let read: @Sendable () -> Readings
    private let ping: @Sendable () async -> Double?
    private let now: @Sendable () -> TimeInterval

    // all below on `queue` only
    private var timer: DispatchSourceTimer?
    private var meter = RateMeter()
    private var readings = Readings()
    private var rates = RateMeter.Rates()
    private var seq = 0
    private var lastAsked: TimeInterval = 0
    private var lastSample: TimeInterval = 0
    private var lastPing = -TimeInterval.infinity
    private var pinging = false
    private var pingMs: Double?

    public init(host: String, cpuName: String, read: @escaping @Sendable () -> Readings,
                ping: @escaping @Sendable () async -> Double?,
                now: @escaping @Sendable () -> TimeInterval = monotonicSeconds) {
        self.host = host
        self.cpuName = cpuName
        self.read = read
        self.ping = ping
        self.now = now
    }

    /// The monitor of this Mac.
    public static func live() -> SystemMonitor {
        let probe = MacProbe()
        return SystemMonitor(host: MacReadings.hostName(), cpuName: MacReadings.cpuName(),
                             read: { probe.read() }, ping: { await Ping.once() })
    }

    public func state() async -> StateFrame {
        await withCheckedContinuation { continuation in
            queue.async {
                self.lastAsked = self.now()
                if self.timer == nil {
                    self.meter.reset()
                    self.sample()
                    self.startTimer()
                } else if self.now() - self.lastSample > RateMeter.maxGap {
                    self.sample()
                }
                self.pingIfDue()
                continuation.resume(returning: self.frame())
            }
        }
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // ticks every second so that both the readings and the pings keep their own pace
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        if now() - lastAsked > Self.idleAfter {
            timer?.cancel()
            timer = nil
            pingMs = nil
            lastPing = -.infinity
            return
        }
        // half a tick of slack, so a timer that fires a little early does not cost a whole second
        if now() - lastSample >= Self.interval - 0.5 { sample() }
        pingIfDue()
    }

    private func sample() {
        lastSample = now()
        readings = read()
        rates = meter.add(readings, at: lastSample)
        seq += 1
    }

    private func pingIfDue() {
        guard !pinging, now() - lastPing >= Self.pingEvery - 0.5 else { return }
        pinging = true
        lastPing = now()
        Task { [weak self, ping] in
            let ms = await ping()
            guard let self else { return }
            queue.async {
                self.pingMs = ms
                self.pinging = false
            }
        }
    }

    private func frame() -> StateFrame {
        let gb = 1024.0 * 1024 * 1024
        func tenth(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        let gpu = readings.gpu.map { gpu in
            StateFrame.GPU(name: gpu.name, util: gpu.util, temp: readings.gpuTemperature, power: nil,
                           vramUsed: gpu.memoryBytes.map { tenth($0 / gb) },
                           vramTotal: readings.memory.map { tenth($0.totalBytes / gb) })
        }
        let pc = StateFrame.PC(cpu: rates.cpu.map(tenth), cpuName: cpuName, cpuTemp: readings.cpuTemperature, cpuPower: nil,
                               ramUsedGb: readings.memory.map { tenth($0.usedBytes / gb) },
                               ramTotalGb: readings.memory.map { tenth($0.totalBytes / gb) },
                               netDownBps: rates.down.map { $0.rounded() }, netUpBps: rates.up.map { $0.rounded() },
                               seq: seq, gpu: gpu)
        return StateFrame(host: host, ts: Int64(Date().timeIntervalSince1970 * 1000), pc: pc,
                          ping: .init(host: Ping.host, ms: pingMs.map { $0.rounded() }))
    }
}
