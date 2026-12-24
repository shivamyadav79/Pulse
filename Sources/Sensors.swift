import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Darwin

// MARK: - Machine profile (MacBookPro15,1 · 15" 2018 · i7-8850H · Radeon Pro 560X)

/// Facts about this exact laptop, used for limits, labels and tips.
enum Machine {
    static let model = sysctlString("hw.model") ?? "Mac"
    static let cpuName = (sysctlString("machdep.cpu.brand_string") ?? "CPU")
        .replacingOccurrences(of: "(R)", with: "").replacingOccurrences(of: "(TM)", with: "")
        .replacingOccurrences(of: " CPU", with: "").replacingOccurrences(of: "  ", with: " ")
    static let physicalCores = Int(sysctlInt("hw.physicalcpu") ?? 6)
    static let logicalCores = Int(sysctlInt("hw.logicalcpu") ?? 12)
    static let memBytes = UInt64(sysctlInt("hw.memsize") ?? 16 << 30)
    static let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    static let isThisLaptop = model == "MacBookPro15,1"

    /// i7-8850H: 2.6 GHz base, 4.3 GHz single-core turbo, 45 W TDP, Tjmax 100 °C.
    static let baseGHz = 2.6, turboGHz = 4.3, tdpWatts = 45.0, tjMax = 100.0
    /// Apple's rated battery life for this model (MacBook Pro 2018) is 1000 cycles.
    static let ratedCycles = 1000

    static var bootDate: Date {
        var tv = timeval(); var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &tv, &size, nil, 0)
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    static func sysctlInt(_ name: String) -> Int64? {
        var v: Int64 = 0; var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        if size == 4 { return Int64(Int32(truncatingIfNeeded: v)) }
        return v
    }
}

// MARK: - Snapshot

struct Fan { var rpm, min, max: Double; var percent: Double { max > min ? Swift.max(0, Swift.min(1, (rpm - min) / (max - min))) : 0 } }

struct GPUInfo { var name: String; var utilization: Double; var discrete: Bool; var vramUsed: Double? }

struct BatteryInfo {
    var percent = 0.0, isCharging = false, onAC = false, cycles = 0
    var designMAh = 0.0, maxMAh = 0.0, temperatureC = 0.0, watts = 0.0
    var condition = "Normal", adapterWatts: Int?, minutesRemaining: Int?
    var health: Double { designMAh > 0 ? maxMAh / designMAh : 0 }
}

struct MemoryInfo {
    var total = 0.0, app = 0.0, wired = 0.0, compressed = 0.0, cached = 0.0, free = 0.0
    var swapUsed = 0.0, swapTotal = 0.0
    var pressure = 1 // 1 normal, 2 warning, 4 critical
    var used: Double { app + wired + compressed }
}

struct Snapshot {
    var date = Date()
    var cpuTotal = 0.0, cpuUser = 0.0, cpuSystem = 0.0
    var perCore: [Double] = []
    var load: (Double, Double, Double) = (0, 0, 0)
    var cpuTemp: Double?, coreTemps: [Double] = []
    var gpuTemp: Double?, gpuProxTemp: Double?, palmTemp: Double?, batteryTemp: Double?, ssdTemp: Double?, memTemp: Double?
    var fans: [Fan] = []
    var systemWatts: Double?
    var speedLimit: Int?       // % from the power manager; <100 means thermal/power throttling
    var thermalState: ProcessInfo.ThermalState = .nominal
    var mem = MemoryInfo()
    var gpus: [GPUInfo] = []
    var battery: BatteryInfo?
    var diskFree = 0.0, diskTotal = 0.0, diskReadRate = 0.0, diskWriteRate = 0.0
    var netIn = 0.0, netOut = 0.0
    var uptime: TimeInterval = 0
}

// MARK: - Sampler

/// Collects every vital in one pass. Rates (CPU, disk, network) are deltas from the previous call.
final class Sampler {
    static let shared = Sampler()

    private var prevTicks: [[UInt32]] = []
    private var prevDisk: (r: UInt64, w: UInt64, t: TimeInterval)?
    private var prevNet: (i: UInt64, o: UInt64, t: TimeInterval)?
    private var lastSpeedCheck: TimeInterval = 0
    private var cachedSpeedLimit: Int?
    private(set) var history: [Double] = []      // CPU total, last 90 samples
    private(set) var tempHistory: [Double] = []
    private(set) var last = Snapshot()

    @discardableResult
    func sample(full: Bool = true) -> Snapshot {
        var s = Snapshot()
        sampleCPU(&s)
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); s.load = (l[0], l[1], l[2])
        sampleThermals(&s)
        s.thermalState = ProcessInfo.processInfo.thermalState
        s.mem = Self.memory()
        if full {
            s.gpus = Self.gpus()
            s.battery = Self.battery()
            sampleDisk(&s)
            sampleNet(&s)
            s.speedLimit = speedLimit()
        } else {
            s.gpus = last.gpus; s.battery = last.battery; s.speedLimit = cachedSpeedLimit
            s.diskFree = last.diskFree; s.diskTotal = last.diskTotal
        }
        s.uptime = Date().timeIntervalSince(Machine.bootDate)
        history.append(s.cpuTotal); if history.count > 90 { history.removeFirst(history.count - 90) }
        if let t = s.cpuTemp { tempHistory.append(t); if tempHistory.count > 90 { tempHistory.removeFirst(tempHistory.count - 90) } }
        last = s
        return s
    }

    private func sampleCPU(_ s: inout Snapshot) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var ticks: [[UInt32]] = []
        for i in 0..<Int(count) {
            let b = i * Int(CPU_STATE_MAX)
            ticks.append((0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[b + $0]) })
        }
        if prevTicks.count == ticks.count {
            var tu = 0.0, ts = 0.0, tt = 0.0
            for (now, old) in zip(ticks, prevTicks) {
                let d = (0..<4).map { Double(now[$0] &- old[$0]) }
                let user = d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_NICE)], sys = d[Int(CPU_STATE_SYSTEM)]
                let total = d.reduce(0, +)
                s.perCore.append(total > 0 ? (user + sys) / total : 0)
                tu += user; ts += sys; tt += total
            }
            if tt > 0 { s.cpuUser = tu / tt; s.cpuSystem = ts / tt; s.cpuTotal = (tu + ts) / tt }
        } else {
            s.perCore = Array(repeating: 0, count: ticks.count)
        }
        prevTicks = ticks
    }

    private func sampleThermals(_ s: inout Snapshot) {
        let smc = SMC.shared
        guard smc.available else { return }
        // Keys verified on MacBookPro15,1: TCXC = CPU (PECI), TC1C–TC6C = the six cores, TGDD = Radeon die,
        // TG0P = GPU proximity, Ts0P = palm rest, TB0T = battery, TH0a = SSD, Tm0P = memory.
        s.cpuTemp = smc.read("TCXC") ?? smc.read("TC0F") ?? smc.read("TC0P")
        s.coreTemps = (1...Machine.physicalCores).compactMap { smc.read("TC\($0)C") }
        s.gpuTemp = smc.read("TGDD"); s.gpuProxTemp = smc.read("TG0P")
        s.palmTemp = smc.read("Ts0P"); s.batteryTemp = smc.read("TB0T")
        s.ssdTemp = smc.read("TH0a"); s.memTemp = smc.read("Tm0P")
        let n = Int(smc.read("FNum") ?? 2)
        for i in 0..<n {
            if let rpm = smc.read("F\(i)Ac") {
                s.fans.append(Fan(rpm: rpm, min: smc.read("F\(i)Mn") ?? 2000, max: smc.read("F\(i)Mx") ?? 6000))
            }
        }
        s.systemWatts = smc.read("PSTR")
    }

    static func memory() -> MemoryInfo {
        var m = MemoryInfo()
        m.total = Double(Machine.memBytes)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if r == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size)
            m.app = Double(stats.internal_page_count &- stats.purgeable_count) * page
            m.wired = Double(stats.wire_count) * page
            m.compressed = Double(stats.compressor_page_count) * page
            m.cached = Double(stats.external_page_count &+ stats.purgeable_count) * page
            m.free = max(0, m.total - m.app - m.wired - m.compressed - m.cached)
        }
        var sw = xsw_usage(); var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0 {
            m.swapUsed = Double(sw.xsu_used); m.swapTotal = Double(sw.xsu_total)
        }
        m.pressure = Int(Machine.sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1)
        return m
    }

    static func gpus() -> [GPUInfo] {
        var out: [GPUInfo] = []
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == kIOReturnSuccess else { return out }
        defer { IOObjectRelease(it) }
        var svc = IOIteratorNext(it)
        while svc != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
               let d = props?.takeRetainedValue() as? [String: Any] {
                let cls = d["IOClass"] as? String ?? ""
                let perf = d["PerformanceStatistics"] as? [String: Any] ?? [:]
                let util = (perf["Device Utilization %"] as? NSNumber)?.doubleValue
                    ?? (perf["GPU Activity(%)"] as? NSNumber)?.doubleValue ?? 0
                let amd = cls.contains("AMD")
                let vram = (perf["vramUsedBytes"] as? NSNumber)?.doubleValue
                if !out.contains(where: { $0.discrete == amd }) {
                    out.append(GPUInfo(name: amd ? "Radeon Pro 560X" : "Intel UHD Graphics 630",
                                       utilization: util / 100, discrete: amd, vramUsed: vram))
                }
            }
            IOObjectRelease(svc)
            svc = IOIteratorNext(it)
        }
        return out.sorted { $0.discrete && !$1.discrete }
    }

    static func battery() -> BatteryInfo? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let d = props?.takeRetainedValue() as? [String: Any] else { return nil }
        func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        var b = BatteryInfo()
        b.cycles = Int(num("CycleCount") ?? 0)
        b.designMAh = num("DesignCapacity") ?? 0
        b.maxMAh = num("AppleRawMaxCapacity") ?? num("NominalChargeCapacity") ?? num("MaxCapacity") ?? 0
        let cur = num("AppleRawCurrentCapacity") ?? num("CurrentCapacity") ?? 0
        b.percent = b.maxMAh > 100 ? min(1, cur / b.maxMAh) : cur / 100
        b.isCharging = d["IsCharging"] as? Bool ?? false
        b.onAC = d["ExternalConnected"] as? Bool ?? false
        b.temperatureC = (num("Temperature") ?? 0) / 100
        let mv = num("Voltage") ?? 0, ma = num("InstantAmperage") ?? num("Amperage") ?? 0
        b.watts = abs(mv * (ma > 32767 ? ma - 65536 : ma)) / 1_000_000
        if let a = d["AdapterDetails"] as? [String: Any], let w = (a["Watts"] as? NSNumber)?.intValue { b.adapterWatts = w }
        if let t = num("TimeRemaining"), t > 0, t < 65535 { b.minutesRemaining = Int(t) }
        // macOS's own condition string ("Normal" / "Service Recommended").
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                   let h = (desc["BatteryHealthCondition"] as? String ?? desc[kIOPSBatteryHealthKey] as? String), !h.isEmpty {
                    b.condition = h == "Good" ? "Normal" : (h == "Check Battery" || h == "Poor" ? "Service Recommended" : h)
                }
            }
        }
        if b.health > 0 && b.health < 0.8 && b.condition == "Normal" { b.condition = "Service Recommended" }
        return b
    }

    private func sampleDisk(_ s: inout Snapshot) {
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            s.diskFree = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
            s.diskTotal = Double(v.volumeTotalCapacity ?? 0)
        }
        var r: UInt64 = 0, w: UInt64 = 0
        var it: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == kIOReturnSuccess {
            var svc = IOIteratorNext(it)
            while svc != 0 {
                if let st = IORegistryEntryCreateCFProperty(svc, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                    r += (st["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                    w += (st["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                }
                IOObjectRelease(svc); svc = IOIteratorNext(it)
            }
            IOObjectRelease(it)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let p = prevDisk, now > p.t, r >= p.r, w >= p.w {
            s.diskReadRate = Double(r - p.r) / (now - p.t); s.diskWriteRate = Double(w - p.w) / (now - p.t)
        }
        prevDisk = (r, w, now)
    }

    private func sampleNet(_ s: inout Snapshot) {
        var inB: UInt64 = 0, outB: UInt64 = 0
        var ifap: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifap) == 0, let first = ifap {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = p {
                let ifa = cur.pointee
                let name = String(cString: ifa.ifa_name)
                if ifa.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), name.hasPrefix("en"), let data = ifa.ifa_data {
                    let d = data.assumingMemoryBound(to: if_data.self).pointee
                    inB += UInt64(d.ifi_ibytes); outB += UInt64(d.ifi_obytes)
                }
                p = ifa.ifa_next
            }
            freeifaddrs(first)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let p = prevNet, now > p.t, inB >= p.i, outB >= p.o {
            s.netIn = Double(inB - p.i) / (now - p.t); s.netOut = Double(outB - p.o) / (now - p.t)
        }
        prevNet = (inB, outB, now)
    }

    /// CPU_Speed_Limit from the power manager (same number `pmset -g therm` prints). Checked every 10 s.
    private func speedLimit() -> Int? {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSpeedCheck < 10, lastSpeedCheck > 0 { return cachedSpeedLimit }
        lastSpeedCheck = now
        var dict: Unmanaged<CFDictionary>?
        if IOPMCopyCPUPowerStatus(&dict) == kIOReturnSuccess, let d = dict?.takeRetainedValue() as? [String: Any] {
            cachedSpeedLimit = (d[kIOPMCPUPowerLimitProcessorSpeedKey] as? NSNumber)?.intValue
        }
        return cachedSpeedLimit
    }
}

// MARK: - Processes

struct ProcInfo { var pid: Int32; var cpu: Double; var rss: Double; var path: String; var user: String }

struct AppUsage {
    var name: String
    var cpu = 0.0, rss = 0.0
    var procs: [ProcInfo] = []
    var bundlePath: String?
    var isSystem = false
}

enum Processes {
    /// One `ps` call; groups helpers (Renderer, GPU, Plugin…) under the app bundle they live in.
    static func snapshot() -> [AppUsage] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,pcpu=,rss=,user=,comm="]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var groups: [String: AppUsage] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let cpu = Double(f[1]), let rss = Double(f[2]) else { continue }
            let path = f[4].trimmingCharacters(in: .whitespaces)
            let info = ProcInfo(pid: pid, cpu: cpu, rss: rss * 1024, path: path, user: String(f[3]))
            var key: String, bundle: String?
            if let r = path.range(of: ".app/") {
                let appPath = String(path[..<r.lowerBound]) + ".app"
                // Outermost .app: helpers live inside the main bundle.
                let outer = appPath.components(separatedBy: ".app/").first.map { $0 + ".app" } ?? appPath
                bundle = outer
                key = (outer as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            } else {
                key = (path as NSString).lastPathComponent
            }
            if key == "com.apple.Virtualization.VirtualMachine" || key.hasPrefix("com.docker") { key = "Docker (Linux VM)" }
            var g = groups[key] ?? AppUsage(name: key, bundlePath: bundle)
            g.cpu += cpu; g.rss += info.rss; g.procs.append(info)
            g.isSystem = g.isSystem || info.user == "root" || path.hasPrefix("/System/") || path.hasPrefix("/usr/")
            groups[key] = g
        }
        return Array(groups.values)
    }
}

// MARK: - Formatting

enum Fmt {
    static func bytes(_ b: Double) -> String {
        let a = abs(b)
        if a >= 1073741824 { return String(format: a >= 100 * 1073741824 ? "%.0f GB" : "%.1f GB", b / 1073741824) }
        if a >= 1048576 { return String(format: "%.0f MB", b / 1048576) }
        if a >= 1024 { return String(format: "%.0f KB", b / 1024) }
        return "\(Int(b)) B"
    }
    static func bytes(_ b: Int64) -> String { bytes(Double(b)) }
    static func rate(_ b: Double) -> String { bytes(b) + "/s" }
    static func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func temp(_ t: Double?) -> String { t.map { "\(Int($0.rounded()))°C" } ?? "–" }
    static func duration(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = Int(t) % 86400 / 3600, m = Int(t) % 3600 / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
    static func ago(_ date: Date?) -> String {
        guard let date else { return "never" }
        let s = Date().timeIntervalSince(date)
        if s < 3600 { return "just now" }
        if s < 86400 { return "\(Int(s / 3600))h ago" }
        let d = Int(s / 86400)
        if d < 60 { return "\(d) days ago" }
        if d < 730 { return "\(d / 30) months ago" }
        return "\(d / 365) years ago"
    }
}
