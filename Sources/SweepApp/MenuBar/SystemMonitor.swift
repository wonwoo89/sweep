import AppKit
import Darwin
import IOKit.ps
import Observation
import SweepCore
import SystemConfiguration

struct BatteryInfo: Equatable {
    let percent: Int
    let isCharging: Bool
    let isCharged: Bool
    let onAC: Bool
    let minutesLeft: Int?

    var state: String {
        if isCharged || (onAC && percent >= 100) { return "완충 상태" }
        if isCharging { return "충전 중" }
        if onAC { return "전원 연결됨" }
        if let m = minutesLeft { return "배터리 사용 중 · \(m / 60):\(String(format: "%02d", m % 60)) 남음" }
        return "배터리 사용 중"
    }

    var symbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

struct BatteryHealth: Equatable {
    let condition: String
    let maxCapacity: String?
    let cycles: Int?

    var isGood: Bool { condition.isEmpty || ["good", "normal"].contains(condition.lowercased()) }

    var summary: String {
        var parts: [String] = []
        if let maxCapacity { parts.append("성능 \(maxCapacity)") }
        if let cycles { parts.append("사이클 \(cycles)") }
        return parts.joined(separator: " · ")
    }
}

struct NetInfo: Equatable {
    let name: String
    let up: Double
    let down: Double
}

struct BTDevice: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let kind: String?
    let battery: String?

    var symbol: String {
        switch kind?.lowercased() {
        case "mouse": "computermouse"
        case "keyboard": "keyboard"
        case "headphones", "headset": "headphones"
        case "speaker": "hifispeaker"
        case "trackpad": "rectangle.and.hand.point.up.left"
        case "gamepad", "game controller": "gamecontroller"
        default: "dot.radiowaves.left.and.right"
        }
    }
}

/// Lightweight system stats for the menu bar panel. Sampled every 2 s only while a panel is visible.
@Observable @MainActor
final class SystemMonitor {
    var volumeName = "Macintosh HD"
    var diskFree: Int64 = 0
    var diskTotal: Int64 = 0
    var memUsed: Int64 = 0
    let memTotal = Int64(ProcessInfo.processInfo.physicalMemory)
    var memPressure = 0
    var cpuLoad: Double?
    var battery: BatteryInfo?
    var network: NetInfo?
    var devices: [BTDevice] = []
    /// From system_profiler (IOKit's BatteryHealth reports "Check Battery" spuriously on Apple Silicon).
    var batteryHealth: BatteryHealth?
    var modelName = "Mac"
    var modelDetail = ""

    private var timer: Timer?
    private var viewers = 0
    private var prevCPU: (busy: UInt64, total: UInt64)?
    private var prevNet: (iface: String, rx: UInt64, tx: UInt64, at: Date)?
    private var lastDevices = Date.distantPast
    private var interfaceNames: [String: String] = [:]

    init() {
        refresh()
        Task {
            let (name, detail) = await Task.detached { SystemMonitor.readModel() }.value
            modelName = name
            modelDetail = detail
        }
    }

    func start() {
        viewers += 1
        guard timer == nil else { return }
        refresh()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        viewers = max(0, viewers - 1)
        if viewers == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    func refresh() {
        readDisk()
        readMemory()
        readCPU()
        battery = Self.readBattery()
        readNetwork()
        if Date().timeIntervalSince(lastDevices) > 30 {
            lastDevices = Date()
            Task {
                async let d = Task.detached { SystemMonitor.readDevices() }.value
                async let h = Task.detached { SystemMonitor.readBatteryHealth() }.value
                devices = await d
                batteryHealth = await h
            }
        }
    }

    // MARK: Health

    var diskFreeRatio: Double { diskTotal > 0 ? Double(diskFree) / Double(diskTotal) : 1 }

    var issues: [String] {
        var out: [String] = []
        if diskFreeRatio < 0.1 { out.append("디스크 여유 공간이 10% 미만입니다") }
        if memPressure >= 80 { out.append("메모리 압력이 높습니다") }
        if let h = batteryHealth, !h.isGood { out.append("배터리 서비스 권장 (\(h.condition))") }
        return out
    }

    // MARK: Readers

    private func readDisk() {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeLocalizedNameKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return }
        diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        diskTotal = Int64(v.volumeTotalCapacity ?? 0)
        if let n = v.volumeLocalizedName { volumeName = n }
    }

    private func readMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            // Same accounting as Activity Monitor: App (anonymous − purgeable) + Wired + Compressed.
            let app = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
            memUsed = (app + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * page
        }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 {
            memPressure = max(0, 100 - Int(level))
        }
    }

    private func readCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        if let p = prevCPU, total > p.total {
            cpuLoad = Double(busy - p.busy) / Double(total - p.total)
        }
        prevCPU = (busy, total)
    }

    private func readNetwork() {
        guard let iface = Self.primaryInterface() else {
            network = nil
            return
        }
        guard let (rx, tx) = Self.interfaceBytes(iface) else { return }
        let now = Date()
        var up = 0.0, down = 0.0
        if let p = prevNet, p.iface == iface {
            let dt = max(0.1, now.timeIntervalSince(p.at))
            down = Double(Self.delta(rx, p.rx)) / dt
            up = Double(Self.delta(tx, p.tx)) / dt
        }
        prevNet = (iface, rx, tx, now)
        network = NetInfo(name: displayName(iface), up: up, down: down)
    }

    private func displayName(_ bsd: String) -> String {
        if let n = interfaceNames[bsd] { return n }
        var name = bsd.hasPrefix("utun") ? "VPN (\(bsd))" : bsd
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for i in all where (SCNetworkInterfaceGetBSDName(i) as String?) == bsd {
                if let n = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { name = n }
            }
        }
        interfaceNames[bsd] = name
        return name
    }

    /// 32-bit interface counters wrap; account for one wrap.
    nonisolated static func delta(_ now: UInt64, _ before: UInt64) -> UInt64 {
        now >= before ? now - before : now + (UInt64(UInt32.max) + 1) - before
    }

    nonisolated static func primaryInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Sweep" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return dict["PrimaryInterface"] as? String
    }

    nonisolated static func interfaceBytes(_ name: String) -> (UInt64, UInt64)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let ifa = cur.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               String(cString: ifa.ifa_name) == name, let data = ifa.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                return (UInt64(d.ifi_ibytes), UInt64(d.ifi_obytes))
            }
            p = ifa.ifa_next
        }
        return nil
    }

    nonisolated static func readBattery() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let tte = d[kIOPSTimeToEmptyKey] as? Int ?? -1
            return BatteryInfo(percent: max > 0 ? cur * 100 / max : cur,
                               isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                               isCharged: d[kIOPSIsChargedKey] as? Bool ?? false,
                               onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                               minutesLeft: tte > 0 ? tte : nil)
        }
        return nil
    }

    nonisolated static func readDevices() -> [BTDevice] {
        let r = Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
        guard r.ok, let root = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let bt = (root["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let connected = bt["device_connected"] as? [[String: Any]] else { return [] }
        return connected.compactMap { entry in
            guard let (name, value) = entry.first, let props = value as? [String: Any] else { return nil }
            let battery = (props["device_batteryLevelMain"] ?? props["device_batteryLevel"]) as? String
            return BTDevice(name: name, kind: props["device_minorType"] as? String, battery: battery)
        }
    }

    nonisolated static func readBatteryHealth() -> BatteryHealth? {
        let r = Shell.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
        guard r.ok, let root = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let sections = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for s in sections {
            guard let info = s["sppower_battery_health_info"] as? [String: Any] else { continue }
            return BatteryHealth(condition: info["sppower_battery_health"] as? String ?? "",
                                 maxCapacity: info["sppower_battery_health_maximum_capacity"] as? String,
                                 cycles: info["sppower_battery_cycle_count"] as? Int)
        }
        return nil
    }

    nonisolated static func readModel() -> (String, String) {
        let r = Shell.run("/usr/sbin/system_profiler", ["SPHardwareDataType", "-json"])
        guard r.ok, let root = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let hw = (root["SPHardwareDataType"] as? [[String: Any]])?.first else { return ("Mac", "") }
        let detail = [hw["chip_type"] as? String, hw["physical_memory"] as? String].compactMap { $0 }.joined(separator: " · ")
        return ((hw["machine_name"] as? String) ?? "Mac", detail)
    }
}

func formatRate(_ bytesPerSecond: Double) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/초"
}
