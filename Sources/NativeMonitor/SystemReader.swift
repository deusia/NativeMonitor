import Foundation
import Darwin
import IOKit

struct Counters: Equatable {
    let first: UInt64
    let second: UInt64
    func rates(since previous: Counters, seconds: TimeInterval) -> (Double, Double)? {
        guard seconds > 0, seconds.isFinite, first >= previous.first, second >= previous.second else { return nil }
        return (Double(first - previous.first) / seconds, Double(second - previous.second) / seconds)
    }
}

/// 累计量用于展示，速率必须在相同的一组驱动实例之间逐个差分。
struct DiskCounters {
    private let devices: [UInt64: Counters]
    let first: UInt64
    let second: UInt64

    init?(devices: [UInt64: Counters]) {
        guard !devices.isEmpty else { return nil }
        var read: UInt64 = 0, written: UInt64 = 0
        for counters in devices.values {
            let (nextRead, readOverflow) = read.addingReportingOverflow(counters.first)
            let (nextWritten, writeOverflow) = written.addingReportingOverflow(counters.second)
            guard !readOverflow, !writeOverflow else { return nil }
            read = nextRead
            written = nextWritten
        }
        self.devices = devices
        first = read
        second = written
    }

    func rates(since previous: DiskCounters, seconds: TimeInterval) -> (Double, Double)? {
        // 设备替换或单盘归零时，即使合计仍增长也应等下一次采样。
        guard devices.count == previous.devices.count else { return nil }
        var read = 0.0, written = 0.0
        for (id, current) in devices {
            guard let old = previous.devices[id],
                  let rate = current.rates(since: old, seconds: seconds) else { return nil }
            read += rate.0
            written += rate.1
        }
        return (read, written)
    }
}

struct CPUCounters {
    let user: UInt64
    let system: UInt64
    let idle: UInt64
    let nice: UInt64
    func percentages(since old: CPUCounters) -> (Double, Double, Double)? {
        guard user >= old.user, system >= old.system, idle >= old.idle, nice >= old.nice else { return nil }
        let u = Double(user - old.user) + Double(nice - old.nice)
        let s = Double(system - old.system), i = Double(idle - old.idle)
        let total = u + s + i
        guard total > 0 else { return nil }
        return (u / total * 100, s / total * 100, i / total * 100)
    }
}

struct MemoryReading {
    let total: UInt64
    let used: UInt64
    let active: UInt64
    let inactive: UInt64
    let wired: UInt64
    let compressed: UInt64
    let free: UInt64
    let swapUsed: UInt64?
}
struct VolumeReading { let total: UInt64; let available: UInt64 }
struct InterfaceCounters {
    let name: String
    let index: UInt32
    let counters: Counters

    // 两批数据均由 network() 按名称排序。同名接口重建后索引可能改变，
    // 即使累计值更大也不能跨接口差分，任一接口变化都要重新建立整机基线。
    static func rates(_ current: [Self], since previous: [Self], seconds: TimeInterval) -> (Double, Double)? {
        guard !current.isEmpty, current.count == previous.count else { return nil }
        var received = 0.0, sent = 0.0
        for (item, old) in zip(current, previous) {
            guard item.name == old.name, item.index == old.index,
                  let rate = item.counters.rates(since: old.counters, seconds: seconds) else { return nil }
            received += rate.0
            sent += rate.1
        }
        return (received, sent)
    }
}

struct CPUCluster: Identifiable, Equatable {
    let id: Int
    let indices: [Int]

    func total(_ values: [Double?]) -> Double? {
        guard !indices.isEmpty, indices.allSatisfy({ $0 >= 0 && $0 < values.count && values[$0] != nil }) else { return nil }
        return indices.reduce(0) { $0 + values[$1]! }
    }
}

enum CoreTopology {
    static func clusters(ids: [Int: Int], count: Int) -> [CPUCluster]? {
        guard count > 0, ids.count == count, (0..<count).allSatisfy({ ids[$0].map { $0 >= 0 } == true }) else { return nil }
        let groups = Dictionary(grouping: 0..<count, by: { ids[$0]! })
        return groups.keys.sorted().map { CPUCluster(id: $0, indices: groups[$0]!.sorted()) }
    }
    // 性能等级只有数量信息时，数量相同的类别不能安全映射到具体核心。
    static func match(types: [Int: String], levels: [(name: String, count: Int)], count: Int) -> [String]? {
        guard count > 0, types.count == count, (0..<count).allSatisfy({ types[$0] != nil }) else { return nil }
        let groups = Dictionary(grouping: types.keys, by: { types[$0]! })
        let groupCounts = groups.values.map(\.count)
        guard groups.count == levels.count, Set(levels.map(\.count)).count == levels.count,
              Set(groupCounts).count == groups.count, Set(groupCounts) == Set(levels.map(\.count)) else { return nil }
        var result = Array(repeating: "", count: count)
        for (_, indices) in groups {
            guard let level = levels.first(where: { $0.count == indices.count }) else { return nil }
            let name: String
            switch level.name { case "Super": name = "超能核"; case "Performance": name = "性能核"; case "Efficiency": name = "能效核"; default: return nil }
            for index in indices { result[index] = name }
        }
        return result.allSatisfy { !$0.isEmpty } ? result : nil
    }
}

struct SystemReader {
    static func cpuCores() -> [CPUCounters]? {
        var processorCount: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount, &info, &count) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.size)) }
        guard processorCount > 0, Int(count) >= Int(processorCount) * Int(CPU_STATE_MAX) else { return nil }
        return (0..<Int(processorCount)).map { index in
            let ticks = info.advanced(by: index * Int(CPU_STATE_MAX))
            return CPUCounters(user: UInt64(UInt32(bitPattern: ticks[Int(CPU_STATE_USER)])),
                               system: UInt64(UInt32(bitPattern: ticks[Int(CPU_STATE_SYSTEM)])),
                               idle: UInt64(UInt32(bitPattern: ticks[Int(CPU_STATE_IDLE)])),
                               nice: UInt64(UInt32(bitPattern: ticks[Int(CPU_STATE_NICE)])))
        }
    }
    static func coreTopology(count: Int) -> (labels: [String]?, clusters: [CPUCluster]?) {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return (nil, nil) }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return (nil, nil) }
        defer { IOObjectRelease(iterator) }
        var types: [Int: String] = [:]
        var clusterIDs: [Int: Int] = [:]
        var duplicateID = false
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard let id = IORegistryEntryCreateCFProperty(child, "logical-cpu-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber else { continue }
            let index = id.intValue
            if types[index] != nil || clusterIDs[index] != nil { duplicateID = true }
            if let data = IORegistryEntryCreateCFProperty(child, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
               let type = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters), !type.isEmpty { types[index] = type }
            if let cluster = IORegistryEntryCreateCFProperty(child, "logical-cluster-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber { clusterIDs[index] = cluster.intValue }
        }
        if duplicateID { return (nil, nil) }
        var levels: [(name: String, count: Int)] = []
        for level in 0..<8 {
            var nameBuffer = [CChar](repeating: 0, count: 128), nameSize = nameBuffer.count
            var cpuCount: Int32 = 0, size = MemoryLayout<Int32>.size
            guard sysctlbyname("hw.perflevel\(level).name", &nameBuffer, &nameSize, nil, 0) == 0,
                  sysctlbyname("hw.perflevel\(level).logicalcpu", &cpuCount, &size, nil, 0) == 0 else { break }
            levels.append((String(cString: nameBuffer), Int(cpuCount)))
        }
        return (CoreTopology.match(types: types, levels: levels, count: count), CoreTopology.clusters(ids: clusterIDs, count: count))
    }
    static func memory() -> MemoryReading? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let total = ProcessInfo.processInfo.physicalMemory
        let active = UInt64(info.active_count) * page
        let wired = UInt64(info.wire_count) * page
        let compressed = UInt64(info.compressor_page_count) * page
        let free = UInt64(info.free_count) * page
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? swap.xsu_used : nil
        // 此口径包含活跃的文件缓存，不等同于应用内存或系统内存压力。
        return MemoryReading(total: total, used: active + wired + compressed, active: active, inactive: UInt64(info.inactive_count) * page, wired: wired, compressed: compressed, free: free, swapUsed: swapUsed)
    }
    static func volume() -> VolumeReading? {
        var stats = statfs()
        guard statfs(NSHomeDirectory(), &stats) == 0 else { return nil }
        return VolumeReading(total: UInt64(stats.f_blocks) * UInt64(stats.f_bsize), available: UInt64(stats.f_bavail) * UInt64(stats.f_bsize))
    }
    static func network() -> [InterfaceCounters]? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var names: [UInt32: String] = [:]
        var cursor = list
        while let item = cursor {
            defer { cursor = item.pointee.ifa_next }
            let entry = item.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_RUNNING) != 0,
                  entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            // 限定 en 前缀，避免将常见 VPN 和桥接接口与底层接口重复计数。
            guard name.hasPrefix("en") else { continue }
            let index = if_nametoindex(name)
            guard index != 0, index <= Int32.max, names[index] == nil else { return nil }
            names[index] = name
        }
        var result: [InterfaceCounters] = []
        for (index, name) in names {
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            // NET_RT_IFLIST2 在部分系统对普通进程截断计数器，IFDATA_GENERAL 返回完整值。
            guard sysctl(&mib, u_int(mib.count), &data, &size, nil, 0) == 0, size == MemoryLayout<ifmibdata>.size else { return nil }
            // 枚举后接口可能被移除，避免把复用索引的新接口记到旧名称下。
            let matches = withUnsafeBytes(of: data.ifmd_name) { bytes in
                bytes.prefix(while: { $0 != 0 }).elementsEqual(name.utf8)
            }
            guard matches else { return nil }
            result.append(InterfaceCounters(name: name, index: index, counters: Counters(first: data.ifmd_data.ifi_ibytes, second: data.ifmd_data.ifi_obytes)))
        }
        return result.sorted { $0.name < $1.name }
    }
    // 磁盘映像的读写可能同时出现在底层磁盘中。仅排除明确的虚拟接口，
    // 未提供协议字段的驱动仍可参与统计。
    static func isVirtualDisk(protocolCharacteristics: [String: Any]?) -> Bool {
        protocolCharacteristics?["Physical Interconnect"] as? String == "Virtual Interface"
    }

    private static func diskProtocol(_ driver: io_registry_entry_t) -> [String: Any]? {
        var device: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(device) }
        return IORegistryEntryCreateCFProperty(device, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
    }

    static func disk() -> DiskCounters? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var devices: [UInt64: Counters] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard !isVirtualDisk(protocolCharacteristics: diskProtocol(service)) else { continue }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let r = statistics["Bytes (Read)"] as? NSNumber, let w = statistics["Bytes (Write)"] as? NSNumber else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, devices[id] == nil else { return nil }
            devices[id] = Counters(first: r.uint64Value, second: w.uint64Value)
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        return DiskCounters(devices: devices)
    }
}
