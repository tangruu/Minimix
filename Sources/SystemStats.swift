import Foundation
import IOKit
import SystemConfiguration

/// Values for the menu bar panel. Rates need two samples, so they are nil the first time.
struct SystemSnapshot {
    struct CPU { let user: Double, system: Double; var idle: Double { max(0, 1 - user - system) } }
    struct GPU { let device: Double, renderer: Double, tiler: Double }
    var cpu: CPU?, gpu: GPU?
    var cpuTemperature: Double?, diskTemperature: Double?
    var diskName = "磁盘", diskFree: Double?, diskTotal: Double?
    var reading: Double?, writing: Double?
    var memoryUsed: Double?
    var fanRPM: Int?
    var receiving: Double?, sending: Double?
    var address: String?
    var power: Double?, charge: Double?
    let memoryTotal = Double(ProcessInfo.processInfo.physicalMemory)
}

/// Samples only when asked. The panel asks once a second while it is open and drops this object when it closes.
final class SystemStats {
    // Apple silicon MacBook Air models may omit even the fan count key.
    static let fanlessAir: Bool = {
        #if arch(arm64)
        let product = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard product != 0 else { return false }
        defer { IOObjectRelease(product) }
        guard let name = IORegistryEntryCreateCFProperty(product, "product-name" as CFString, nil, 0)?.takeRetainedValue() as? Data else { return false }
        return name.starts(with: "MacBook Air".utf8)
        #else
        return false
        #endif
    }()
    static let chip = text("machdep.cpu.brand_string") ?? "处理器"
    static let gpu: (name: String, cores: Int?) = {
        let properties = gpuProperties(["model", "gpu-core-count"])
        return (properties?["model"] as? String ?? "图形处理器", properties?["gpu-core-count"] as? Int)
    }()
    private let queue = DispatchQueue(label: "Minimix.SystemStats", qos: .utility)
    // Used on `queue` only.
    private var ticks: [UInt32]?
    private var counters: (time: DispatchTime, disk: (Double, Double)?, network: (name: String, received: Double, sent: Double)?)?
    /// Opened with the first value that needs it and closed together with this object.
    private lazy var smc = SMC()
    private var space: (name: String, free: Double, total: Double)?
    private var charge: Double?
    private var slowRead: DispatchTime?
    private var count = 0

    enum Part { case cpu, temperature, gpu, disk, memory, network, fan
        /// Only for the menu bar: whole-machine power, free space without disk activity, and the battery level.
        case power, space, battery
    }
    func sample(_ parts: Set<Part>, _ done: @escaping (SystemSnapshot) -> Void) {
        queue.async { [self] in
            let result = snapshot(parts)
            DispatchQueue.main.async { done(result) }
        }
    }

    private func snapshot(_ parts: Set<Part>) -> SystemSnapshot {
        var result = SystemSnapshot()
        defer { count += 1 }
        if parts.contains(.cpu) { result.cpu = cpu() }
        if parts.contains(.gpu), let load = Self.gpuProperties(["PerformanceStatistics"])?["PerformanceStatistics"] as? Properties {
            func share(_ name: String) -> Double { ((load[name + " Utilization %"] as? NSNumber)?.doubleValue ?? 0) / 100 }
            result.gpu = .init(device: share("Device"), renderer: share("Renderer"), tiler: share("Tiler"))
        }
        if !parts.isDisjoint(with: [.temperature, .disk, .power, .fan]), let smc {
            if parts.contains(.fan) { result.fanRPM = smc.fanRPM() }
            if parts.contains(.temperature) { result.cpuTemperature = CPUSensor.read(smc) }
            if parts.contains(.power) { result.power = smc.float("PSTR") }
            if parts.contains(.disk) { result.diskTemperature = smc.float("TH0x").flatMap { $0 > 5 && $0 < 110 ? $0 : nil } }
        }
        // Free space changes slowly and is the most expensive value here.
        if parts.contains(.disk), count % 10 == 0 { space = Self.space() }
        if !parts.isDisjoint(with: [.space, .battery]), slowRead.map({ DispatchTime.now().uptimeNanoseconds - $0.uptimeNanoseconds > 55_000_000_000 }) ?? true {
            slowRead = .now()
            if parts.contains(.space) { space = Self.space() }
            if parts.contains(.battery) { charge = Self.charge() }
        }
        result.charge = charge
        if let space { (result.diskName, result.diskFree, result.diskTotal) = (space.name, space.free, space.total) }
        if parts.contains(.memory) { result.memoryUsed = Self.memoryUsed() }

        let primary = parts.contains(.network) ? Self.primaryInterface() : nil
        result.address = primary?.address
        let now = (time: DispatchTime.now(), disk: parts.contains(.disk) ? Self.diskBytes() : nil, network: primary.flatMap { Self.networkBytes($0.name) })
        if let counters {
            let seconds = Double(now.time.uptimeNanoseconds - counters.time.uptimeNanoseconds) / 1e9
            func rate(_ new: Double, _ old: Double) -> Double? { seconds > 0 && new >= old ? (new - old) / seconds : nil }
            if let new = now.disk, let old = counters.disk { (result.reading, result.writing) = (rate(new.0, old.0), rate(new.1, old.1)) }
            if let new = now.network, let old = counters.network, new.name == old.name {
                (result.receiving, result.sending) = (rate(new.received, old.received), rate(new.sent, old.sent))
            }
        }
        counters = now
        return result
    }

    private func cpu() -> SystemSnapshot.CPU? {
        var info = host_cpu_load_info(), size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &size) }
        }
        guard status == KERN_SUCCESS else { return nil }
        let new = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3] // user, system, idle, nice
        defer { ticks = new }
        guard let ticks else { return nil }
        let used = zip(new, ticks).map { Double($0 &- $1) }, total = used.reduce(0, +)
        return total > 0 ? .init(user: (used[0] + used[3]) / total, system: used[1] / total) : nil
    }
    private static func memoryUsed() -> Double? {
        var info = vm_statistics64(), size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(host, HOST_VM_INFO64, $0, &size) }
        }
        guard status == KERN_SUCCESS else { return nil }
        // App memory, wired and compressed, the same parts Activity Monitor counts as used.
        let pages = Double(info.internal_page_count) - Double(info.purgeable_count) + Double(info.wire_count) + Double(info.compressor_page_count)
        return max(0, pages) * Double(vm_kernel_page_size)
    }
    private static func space() -> (name: String, free: Double, total: Double)? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys), let total = values.volumeTotalCapacity else { return nil }
        return (values.volumeLocalizedName ?? "磁盘", Double(values.volumeAvailableCapacityForImportantUsage ?? 0), Double(total))
    }
    private static func charge() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Double? { (IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? NSNumber)?.doubleValue }
        guard let now = value("CurrentCapacity"), let full = value("MaxCapacity"), full > 0 else { return nil }
        return min(1, now / full)
    }
    private static func diskBytes() -> (Double, Double)? {
        let all = services("IOBlockStorageDriver", key: "Statistics")
        guard !all.isEmpty else { return nil }
        func sum(_ name: String) -> Double { all.reduce(0) { $0 + (($1[name] as? NSNumber)?.doubleValue ?? 0) } }
        return (sum("Bytes (Read)"), sum("Bytes (Write)"))
    }
    private static func primaryInterface() -> (name: String, address: String?)? {
        guard let store = SCDynamicStoreCreate(nil, "Minimix" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? Properties,
              let name = global["PrimaryInterface"] as? String else { return nil }
        let details = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(name)/IPv4" as CFString) as? Properties
        return (name, (details?["Addresses"] as? [String])?.first)
    }
    private static func networkBytes(_ name: String) -> (name: String, received: Double, sent: Double)? {
        var query = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(if_nametoindex(name))], length = 0
        guard query[5] != 0, sysctl(&query, 6, nil, &length, nil, 0) == 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&query, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { bytes in
            guard length >= MemoryLayout<if_msghdr2>.size else { return nil }
            let header = bytes.loadUnaligned(as: if_msghdr2.self)
            guard Int32(header.ifm_type) == RTM_IFINFO2 else { return nil }
            return (name, Double(header.ifm_data.ifi_ibytes), Double(header.ifm_data.ifi_obytes))
        }
    }
    // Some drivers only publish their counters when serializing the entire registry entry.
    private static func gpuProperties(_ keys: [String]) -> Properties? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var result = Properties()
        for key in keys {
            guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0) else {
                var all: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &all, nil, 0) == KERN_SUCCESS else { return nil }
                return all?.takeRetainedValue() as? Properties
            }
            result[key] = value.takeRetainedValue()
        }
        return result
    }

    private static func services(_ name: String, key: String) -> [Properties] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [Properties] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let value = IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? Properties {
                result.append(value)
            }
        }
        return result
    }
    private static func text(_ name: String) -> String? {
        var length = 0
        guard sysctlbyname(name, nil, &length, nil, 0) == 0, length > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        return sysctlbyname(name, &buffer, &length, nil, 0) == 0 ? String(cString: buffer) : nil
    }
    static func uptime() -> String {
        var boot = timeval(), length = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 else { return "—" }
        let minutes = max(0, Int(Date().timeIntervalSince1970) - boot.tv_sec) / 60
        let parts = [(minutes / 1440, "天"), (minutes / 60 % 24, "小时"), (minutes % 60, "分钟")]
        return parts.drop { $0.0 == 0 && $0.1 != "分钟" }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}
