import CoreWLAN
import IOKit
import Network
import SwiftUI

struct Metric: Identifiable, Equatable, Sendable {
    let title: String
    var value: String
    var fill: Double?
    var id: String { title }
    var isInterface: Bool = false
    init(_ title: String, _ value: String, _ fill: Double? = nil) {
        self.title = title
        self.value = value
        self.fill = fill
    }
}

struct Volume: Identifiable, Sendable {
    let id: URL
    let removable: Bool
    let used: Int64
    let size: Int64
    let format: String
    var name: String = ""
}

struct Traffic: Sendable {
    var name: String
    var down: UInt32
    var up: UInt32
    var addresses: [String]
    static func delta(_ new: UInt32, _ old: UInt32) -> Int64 {
        if new < old && old < 0xf000_0000 { return 0 }
        return Int64(new &- old)
    }
    static func interfaces() -> [String: Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [:] }
        defer { freeifaddrs(head) }
        var result: [String: Self] = [:]
        for ptr in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let item = ptr.pointee
            guard item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                let addr = item.ifa_addr
            else { continue }
            let name = String(cString: item.ifa_name)
            var info = result[name] ?? Self(name: name, down: 0, up: 0, addresses: [])
            switch Int32(addr.pointee.sa_family) {
            case AF_LINK:
                if let p = item.ifa_data?.assumingMemoryBound(to: if_data.self).pointee {
                    info.down = p.ifi_ibytes
                    info.up = p.ifi_obytes
                }
            case AF_INET, AF_INET6:
                var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0,
                    NI_NUMERICHOST)
                    == 0
                {
                    let ip = String(
                        decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                        as: UTF8.self)
                    if !ip.hasPrefix("fe80:") { info.addresses.append(ip) }
                }
            default: break
            }
            result[name] = info
        }
        return result.filter { !$0.value.addresses.isEmpty }
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func percent(_ n: Double) -> String { String(format: "%.0f%%", n * 100) }

private func ioProperties(_ name: String) -> [String: Any] {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(name))
    guard service != 0 else { return [:] }
    defer { IOObjectRelease(service) }
    var dict: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &dict, kCFAllocatorDefault, 0) == KERN_SUCCESS
    else { return [:] }
    return dict?.takeRetainedValue() as? [String: Any] ?? [:]
}

// Match counters by registry ID so attaching or ejecting a drive cannot create a spike.
struct DiskCounters: Sendable {
    let read: Int64
    let write: Int64

    static func all() -> [UInt64: Self] {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(
                kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
                == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(iterator) }
        var counters: [UInt64: Self] = [:]
        while true {
            let driver = IOIteratorNext(iterator)
            guard driver != 0 else { break }
            defer { IOObjectRelease(driver) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS,
                let stats = IORegistryEntryCreateCFProperty(
                    driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    as? [String: Any],
                let read = stats["Bytes (Read)"] as? Int64,
                let write = stats["Bytes (Write)"] as? Int64
            else { continue }
            counters[id] = Self(read: read, write: write)
        }
        return counters
    }
}

struct Reading: Sendable {
    let time: Date
    var value: Double
    var secondary: Double?
}

enum Trend: Hashable {
    case cpu, gpu, memory, network, storage, battery, systemPower
}

func speed(_ rate: Double) -> String {
    let unit = rate >= 1e9 ? "GB" : rate >= 1e6 ? "MB" : rate >= 1e3 ? "KB" : "B"
    let divisor: Double = rate >= 1e9 ? 1e9 : rate >= 1e6 ? 1e6 : rate >= 1e3 ? 1e3 : 1
    let value = rate / divisor
    return value.formatted(.number.precision(.fractionLength(value >= 100 || unit == "B" ? 0 : 1)))
        + " " + unit + "/s"
}

struct Sampling: Sendable {
    var lastCPU: [[UInt32]] = []
    var lastTraffic: [String: Traffic] = [:]
    var lastTime: Double = 0
    var download: Double = 0
    var upload: Double = 0
    var session: Int64 = 0
    var day: Int64 = 0
    var dayStart = Calendar.current.startOfDay(for: Date())
    var diskSample: (time: Double, counters: [UInt64: DiskCounters])?
    var diskRates: (read: Double, write: Double)?
    var coreLoads: [Double] = []
    var systemWatts: Double?
    var results: [Tool: [Metric]] = [:]
    var volumes: [Volume] = []
    var power = PowerState()
    mutating func sample(_ tools: Set<Tool>) {
        if tools.contains(.system) { results[.system] = system() }
        if tools.contains(.network) { results[.network] = network() }
        if tools.contains(.storage) { results[.storage] = storage() }
        if tools.contains(.battery) { results[.battery] = battery() }
    }
    mutating func system() -> [Metric] {
        func memorySize(_ n: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: n, countStyle: .memory)
        }
        var rows: [Metric] = []
        coreLoads = []
        var count: UInt32 = 0
        var size: mach_msg_type_number_t = 0
        var pointer: processor_info_array_t?
        if host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &pointer, &size)
            == KERN_SUCCESS, let pointer
        {
            defer {
                vm_deallocate(
                    mach_task_self_, vm_address_t(UInt(bitPattern: pointer)),
                    vm_size_t(Int(size) * 4))
            }
            var cores: [[UInt32]] = []
            var loads: [Double] = []
            for i in 0..<Int(count) {
                let t = (0..<4).map { UInt32(bitPattern: pointer[4 * i + $0]) }
                if lastCPU.indices.contains(i) {
                    let delta = zip(t, lastCPU[i]).map { Double($0.0 &- $0.1) }
                    let total = delta.reduce(0, +)
                    loads.append(total > 0 ? 1 - delta[Int(CPU_STATE_IDLE)] / total : 0)
                }
                cores.append(t)
            }
            lastCPU = cores
            if !loads.isEmpty {
                let avg = loads.reduce(0, +) / Double(loads.count)
                rows.append(Metric("CPU", percent(avg), avg))
                coreLoads = loads
            }
        }
        if let perf = ioProperties("IOAccelerator")["PerformanceStatistics"] as? [String: Any],
            let gpu = perf["Device Utilization %"] as? Double
        {
            rows.append(Metric("GPU", percent(gpu / 100), gpu / 100))
        }
        var vm = vm_statistics64()
        var length = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
        let rc = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &length)
            }
        }
        if rc == KERN_SUCCESS {
            let page = Int64(getpagesize())
            let physical = Int64(ProcessInfo.processInfo.physicalMemory)
            let used = max(
                0,
                min(
                    physical,
                    (Int64(vm.internal_page_count) + Int64(vm.wire_count)
                        + Int64(vm.compressor_page_count)
                        - Int64(vm.purgeable_count)) * page))
            rows.append(
                Metric(
                    "Memory", memorySize(used) + " / " + memorySize(physical),
                    Double(used) / Double(physical)
                ))
            rows.append(Metric("Compressed", memorySize(Int64(vm.compressor_page_count) * page)))
            rows.append(Metric("File cache", memorySize(Int64(vm.external_page_count) * page)))
        }
        var pressure: Int32 = 0
        var n = 4
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &n, nil, 0) == 0 {
            rows.append(
                Metric(
                    "Memory pressure",
                    localized(pressure == 1 ? "Normal" : pressure == 2 ? "Warning" : "Critical")))
        }
        var swap = xsw_usage()
        n = MemoryLayout.size(ofValue: swap)
        if sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 {
            rows.append(Metric("Swap", memorySize(Int64(swap.xsu_used))))
        }
        var name = [CChar](repeating: 0, count: 128)
        n = name.count
        if sysctlbyname("machdep.cpu.brand_string", &name, &n, nil, 0) == 0 {
            rows.append(
                Metric(
                    "Processor",
                    String(
                        decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                        as: UTF8.self)))
        }
        rows.append(
            Metric(
                "Uptime",
                Duration.seconds(Int(ProcessInfo.processInfo.systemUptime)).formatted(
                    .units(allowed: [.days, .hours, .minutes], width: .abbreviated))))
        return rows
    }
    mutating func network() -> [Metric] {
        let items = Traffic.interfaces()
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(now - lastTime, 0.01)
        let links = items.values.sorted { $0.name < $1.name }
        let physical = links.filter { $0.name.hasPrefix("en") || $0.name.hasPrefix("pdp_ip") }
        var rx: Int64 = 0
        var tx: Int64 = 0
        for line in physical {
            guard let old = lastTraffic[line.name] else { continue }
            rx += Traffic.delta(line.down, old.down)
            tx += Traffic.delta(line.up, old.up)
        }
        download = Double(rx) / elapsed
        upload = Double(tx) / elapsed
        session += rx + tx
        if !Calendar.current.isDateInToday(dayStart) {
            dayStart = Calendar.current.startOfDay(for: Date())
            day = 0
        }
        day += rx + tx
        lastTraffic = items
        lastTime = now
        var rows = [
            Metric("Download", "↓ " + speed(download)),
            Metric("Upload", "↑ " + speed(upload)),
            Metric("Session", bytes(session)), Metric("Today", bytes(day)),
        ]
        let wireless = CWWiFiClient.shared().interface()
        if let wifi = wireless, wifi.powerOn(), wifi.rssiValue() < 0 {
            rows.append(
                Metric(
                    "Wi-Fi",
                    (wifi.ssid() ?? wifi.interfaceName ?? "") + " · \(wifi.rssiValue()) dBm"))
        }
        let preferred = wireless?.interfaceName
        let ordered = links.sorted { lhs, rhs in
            func rank(_ link: Traffic) -> Int {
                if link.name == preferred { return 0 }
                return link.name.hasPrefix("en") ? 1 : 2
            }
            return rank(lhs) < rank(rhs)
        }
        for item in ordered {
            var row = Metric(
                item.name.hasPrefix("utun") ? localized("Tunnel") + " " + item.name : item.name,
                item.addresses.sorted { !$0.contains(":") && $1.contains(":") }.joined(
                    separator: "\n"))
            row.isInterface = true
            rows.append(row)
        }
        return rows
    }
    mutating func storage() -> [Metric] {
        let keys: Set<URLResourceKey> = [
            .volumeIsLocalKey, .volumeNameKey, .volumeIsEjectableKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeLocalizedFormatDescriptionKey,
        ]
        volumes =
            (FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? [])
            .compactMap { url in
                guard let v = try? url.resourceValues(forKeys: keys), v.volumeIsLocal == true,
                    let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity,
                    total > 0
                else { return nil }
                return Volume(
                    id: url, removable: v.volumeIsEjectable == true,
                    used: Int64(max(0, total - free)),
                    size: Int64(total), format: v.volumeLocalizedFormatDescription ?? "",
                    name: v.volumeName ?? url.lastPathComponent)
            }
        let now = ProcessInfo.processInfo.systemUptime
        let stats = DiskCounters.all()
        defer { diskSample = (now, stats) }
        diskRates = nil
        guard let old = diskSample, now - old.time > 0.01 else { return [] }
        var read = 0.0
        var write = 0.0
        var valid = false
        for (id, current) in stats {
            guard let prior = old.counters[id], current.read >= prior.read,
                current.write >= prior.write
            else { continue }
            read += Double(current.read - prior.read) / (now - old.time)
            write += Double(current.write - prior.write) / (now - old.time)
            valid = true
        }
        guard valid else { return [] }
        diskRates = (read, write)
        return [Metric("Read", speed(read)), Metric("Write", speed(write))]
    }
    mutating func battery() -> [Metric] {
        systemWatts = nil
        power = .read()
        guard let p = power.percent else { return [Metric("Battery", localized("Unavailable"))] }
        var rows = [
            Metric("Battery", "\(p)%", Double(p) / 100),
            Metric(
                "Power", localized(power.charging ? "Charging" : power.ac ? "Adapter" : "Battery")),
        ]
        let info = ioProperties("AppleSmartBattery")
        if let status = info["PermanentFailureStatus"] as? Int, status != 0 {
            rows.append(Metric("Condition", localized("Service recommended")))
        } else if let health = info["BatteryHealth"] as? String {
            rows.append(Metric("Condition", health))
        }
        if let cycle = info["CycleCount"] as? Int { rows.append(Metric("Cycles", String(cycle))) }
        if let temp = info["Temperature"] as? Double, temp > 0, temp < 10000 {
            rows.append(Metric("Temperature", String(format: "%.1f °C", temp / 100)))
        }
        if let watts = (info["AdapterDetails"] as? [String: Any])?["Watts"] as? Int {
            rows.append(Metric("Adapter rating", "\(watts) W"))
        }
        let data = info["BatteryData"] as? [String: Any]
        if let design = (data?["DesignCapacity"] ?? info["DesignCapacity"]) as? Double, design > 0,
            let cap = (data?["NominalChargeCapacity"] ?? info["AppleRawMaxCapacity"]) as? Double,
            cap > 0
        {
            rows.append(Metric("Estimated capacity", percent(min(1, cap / design))))
        }
        if let telemetry = info["PowerTelemetryData"] as? [String: Any],
            let load = telemetry["SystemLoad"] as? Double, (0...500_000).contains(load)
        {
            systemWatts = load / 1000
        }
        if let time = power.minutes, time > 0 {
            rows.append(
                Metric(
                    power.charging ? "Until full" : "Remaining",
                    Duration.seconds(time * 60).formatted(.units(allowed: [.hours, .minutes]))))
        }
        return rows
    }
}

@MainActor
final class Meter: ObservableObject {
    @Published var snapshot = Sampling()
    // Published with snapshot, once per tick for all the series.
    private(set) var history: [Trend: [Reading]] = [:]
    private func append(_ key: Trend, _ value: Double?, _ time: Date, secondary: Double? = nil) {
        guard let value, value.isFinite else { return }
        history[key, default: []].append(Reading(time: time, value: value, secondary: secondary))
        if history[key, default: []].count > 60 { history[key]?.removeFirst() }
    }
    var update: (() -> Void)?
    var task: Task<Void, Never>?
    var alerted: Set<String> = []
    var tools: Set<Tool> = []
    var visible: Tool?
    var storageAlert = false
    func stop() {
        task?.cancel()
        task = nil
        tools = []
    }
    func shortValue(_ tool: Tool) -> String {
        if tool == .storage, let main = snapshot.volumes.first(where: { $0.id.path == "/" }) {
            return bytes(main.size - main.used)
        }
        if tool == .system {
            return snapshot.results[tool]?.first(where: { $0.title == "CPU" })?.value ?? ""
        }
        return snapshot.results[tool]?.first?.value ?? ""
    }
    func observe(visible: Tool?, extras: Set<Tool>, enabled: Set<Tool>) {
        var wanted = extras.intersection([.battery, .storage, .network, .system])
        if let visible, [.battery, .storage, .network, .system].contains(visible) {
            wanted.insert(visible)
        }
        if UserDefaults.standard.integer(forKey: "chargeAlert") > 0 { wanted.insert(.battery) }
        if UserDefaults.standard.integer(forKey: "diskAlert") > 0 { wanted.insert(.storage) }
        if UserDefaults.standard.bool(forKey: "trackTraffic") { wanted.insert(.network) }
        wanted.formIntersection(enabled)
        if wanted == tools && self.visible == visible { return }
        stop()
        self.visible = visible
        tools = wanted
        if !wanted.contains(.system) { snapshot.lastCPU = [] }
        if !wanted.contains(.storage) { snapshot.diskSample = nil }
        if !wanted.contains(.network) { snapshot.lastTraffic = [:] }
        if wanted.contains(.network), snapshot.day == 0,
            UserDefaults.standard.object(forKey: "trafficDay") as? Date == snapshot.dayStart
        {
            snapshot.day = Int64(UserDefaults.standard.integer(forKey: "trafficBytes"))
        }
        guard !tools.isEmpty else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled {
                let previous = self.snapshot
                let needed = self.tools
                let sample = await Task.detached(priority: .utility) {
                    var s = previous
                    s.sample(needed)
                    return s
                }.value
                guard !Task.isCancelled else { return }
                self.publish(sample)
                // Rates need two samples. Get the first delta quickly when the panel opens.
                if (visible == .system && previous.lastCPU.isEmpty && !sample.lastCPU.isEmpty)
                    || (visible == .network && previous.lastTraffic.isEmpty
                        && !sample.lastTraffic.isEmpty)
                    || (visible == .storage && previous.diskSample == nil
                        && sample.diskSample != nil)
                {
                    try? await Task.sleep(for: .milliseconds(350))
                    continue
                }
                try? await Task.sleep(
                    for: .seconds(
                        needed.contains(visible ?? .board)
                            ? 2 : !extras.isDisjoint(with: needed) ? 5 : 60))
            }
        }
    }
    func publish(_ s: Sampling) {
        let now = Date()
        if tools.contains(.network) {
            if s.day != snapshot.day {
                UserDefaults.standard.set(s.day, forKey: "trafficBytes")
                UserDefaults.standard.set(s.dayStart, forKey: "trafficDay")
            }
            if snapshot.lastTime > 0 && !snapshot.lastTraffic.isEmpty {
                append(.network, s.download, now, secondary: s.upload)
            }
        }
        if tools.contains(.system) {
            let rows = s.results[.system]
            append(.cpu, rows?.first { $0.title == "CPU" }?.fill, now)
            append(.gpu, rows?.first { $0.title == "GPU" }?.fill, now)
            append(.memory, rows?.first { $0.title == "Memory" }?.fill, now)
        }
        if tools.contains(.storage), let rates = s.diskRates {
            append(.storage, rates.read, now, secondary: rates.write)
        }
        if tools.contains(.battery) {
            append(.battery, s.power.percent.map { Double($0) / 100 }, now)
            append(.systemPower, s.systemWatts, now)
        }
        let limit = UserDefaults.standard.integer(forKey: "chargeAlert")
        if tools.contains(.battery), limit > 0, let old = snapshot.power.percent,
            let new = s.power.percent,
            old > limit && new <= limit || old < limit && new >= limit
        {
            notifyUser(localized("Battery") + " \(new)%")
        }
        let threshold = UserDefaults.standard.integer(forKey: "diskAlert")
        let low =
            threshold > 0
            && s.volumes.contains {
                Double($0.size - $0.used) / Double($0.size) < Double(threshold) / 100
            }
        if low && !storageAlert && tools.contains(.storage) {
            notifyUser(localized("Low disk space"))
        }
        storageAlert = low
        snapshot = s
        update?()
    }
}
