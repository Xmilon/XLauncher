import Metal
import SwiftUI

/// Reads what iOS lets an app see about the whole iPhone, once a second while the monitor is on screen.
@MainActor @Observable final class Monitor {
    struct Memory { var apps = 0.0, system = 0.0, compressed = 0.0, free = 0.0 }
    /// Numbers only the helper gets (Debugger/Battery.swift).
    struct Battery: Decodable {
        var SystemLoad, AppleRawMaxCapacity, DesignCapacity, CycleCount, CurrentCapacity: Int?
        var health: Int? { AppleRawMaxCapacity.flatMap { now in DesignCapacity.flatMap { $0 > 0 ? min(100, now * 100 / $0) : nil } } }
    }
    struct Row: Identifiable { let id: String, name: String, icon: URL?
        /// Nil when the app does not report.
        let usage: (memory: Int, processor: Double)?
    }

    static let seconds = 60
    private(set) var cores: [Double] = []
    private(set) var processor: [Double] = []
    private(set) var down: [Double] = []
    private(set) var up: [Double] = []
    private(set) var memory = Memory()
    private(set) var rows: [Row] = []
    private(set) var battery: Battery?
    /// Why there are no battery details.
    private(set) var batteryProblem: String?
    private(set) var level = 0
    private(set) var isCharging = false
    private(set) var heat = ProcessInfo.ThermalState.nominal
    private(set) var storage = (used: 0.0, total: 0.0)

    private var lastCores: [[UInt32]] = []
    private var lastTraffic: (down: [String: UInt32], up: [String: UInt32], at: ContinuousClock.Instant)?

    func read() {
        let counters = Self.coreCounters()
        if lastCores.count == counters.count {
            cores = zip(lastCores, counters).map { Usage.busy(from: $0, to: $1, idle: Int(CPU_STATE_IDLE)) }
            add(cores.reduce(0, +) / Double(max(1, cores.count)), to: &processor)
        }
        lastCores = counters

        let traffic = Self.traffic(), now = ContinuousClock.now
        if let last = lastTraffic {
            let passed = (now - last.at) / .seconds(1)
            add(Usage.rate(from: last.down, to: traffic.down, seconds: passed), to: &down)
            add(Usage.rate(from: last.up, to: traffic.up, seconds: passed), to: &up)
        }
        lastTraffic = (traffic.down, traffic.up, now)

        memory = Self.readMemory()
        heat = ProcessInfo.processInfo.thermalState
        UIDevice.current.isBatteryMonitoringEnabled = true
        level = Int((UIDevice.current.batteryLevel * 100).rounded())
        isCharging = [.charging, .full].contains(UIDevice.current.batteryState)
        if let values = try? documentsFolder.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage {
            storage = (Double(total) - Double(free), Double(total))
        }
        let own = Row(id: "", name: "XLauncher", icon: Bundle.main.url(forResource: "icon", withExtension: "png"), usage: (Int(XLMemoryUse()), XLProcessorUse(nil)))
        rows = ([own] + Switcher.shared.openApps.map { app, _ in Row(id: app.id, name: app.name, icon: app.icon, usage: Developer.usage(of: app)) })
            .sorted { ($0.usage?.memory ?? 0) > ($1.usage?.memory ?? 0) }
    }

    func readBattery() async {
        guard let pairing = try? Data(contentsOf: JIT.pairingFile) else { batteryProblem = "Set up JIT to also see power use and battery health."; return }
        let answer = Answer()
        let error: String? = await withCheckedContinuation { continuation in
            XLRunHelper(["mode": "battery", "pairing": pairing], { @Sendable in answer.set($0) }, { @Sendable in continuation.resume(returning: $0) })
        }
        if let new = answer.text.flatMap({ try? JSONDecoder().decode(Battery.self, from: Data($0.utf8)) }) {
            battery = new
            batteryProblem = nil
        } else {
            battery = nil
            batteryProblem = error == nil ? "This iPhone gives no battery details." : "Turn on the loopback VPN (Clash Mi) to also see power use and battery health."
        }
    }

    /// The helper's progress comes on another thread.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var text: String? { lock.withLock { value } }
        func set(_ text: String) { lock.withLock { value = text } }
    }

    private func add(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > Self.seconds { history.removeFirst() }
    }

    // MARK: iOS's counters

    private static func coreCounters() -> [[UInt32]] {
        var cores: natural_t = 0, info: processor_info_array_t?, count: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        return (0..<Int(cores)).map { core in (0..<states).map { UInt32(bitPattern: info[core * states + $0]) } }
    }

    private static func readMemory() -> Memory {
        var stats = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) } }
        guard result == KERN_SUCCESS else { return Memory() }
        let page = Double(getpagesize()), total = Double(ProcessInfo.processInfo.physicalMemory)
        let apps = Double(stats.internal_page_count &- min(stats.purgeable_count, stats.internal_page_count)) * page
        let system = Double(stats.wire_count) * page, compressed = Double(stats.compressor_page_count) * page
        return Memory(apps: apps, system: system, compressed: compressed, free: max(0, total - apps - system - compressed))
    }

    /// Wi-Fi and mobile data only: a VPN's own interface would count everything twice.
    private static func traffic() -> (down: [String: UInt32], up: [String: UInt32]) {
        var first: UnsafeMutablePointer<ifaddrs>?, down: [String: UInt32] = [:], up: [String: UInt32] = [:]
        guard getifaddrs(&first) == 0 else { return (down, up) }
        defer { freeifaddrs(first) }
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            down[name] = data.ifi_ibytes
            up[name] = data.ifi_obytes
        }
        return (down, up)
    }

    // MARK: What never changes

    /// iOS only tells an app the code, so newer models show that.
    static let model: String = {
        var system = utsname()
        uname(&system)
        let code = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let names = [
            "12,1": "11", "12,3": "11 Pro", "12,5": "11 Pro Max", "12,8": "SE (2nd generation)",
            "13,1": "12 mini", "13,2": "12", "13,3": "12 Pro", "13,4": "12 Pro Max",
            "14,4": "13 mini", "14,5": "13", "14,2": "13 Pro", "14,3": "13 Pro Max", "14,6": "SE (3rd generation)",
            "14,7": "14", "14,8": "14 Plus", "15,2": "14 Pro", "15,3": "14 Pro Max",
            "15,4": "15", "15,5": "15 Plus", "16,1": "15 Pro", "16,2": "15 Pro Max",
            "17,3": "16", "17,4": "16 Plus", "17,1": "16 Pro", "17,2": "16 Pro Max", "17,5": "16e",
            "18,3": "17", "18,1": "17 Pro", "18,2": "17 Pro Max", "18,4": "Air",
        ]
        return names[code.replacingOccurrences(of: "iPhone", with: "")].map { "iPhone \($0)" } ?? code
    }()

    /// Such as A17 Pro; iOS names the chip only through its graphics part.
    static let chip = MTLCreateSystemDefaultDevice()?.name.replacingOccurrences(of: "Apple ", with: "").replacingOccurrences(of: " GPU", with: "")
}
