// Metric readers. Formulas for memory, battery and per-process usage follow Stats
// (https://github.com/exelban/stats), MIT, (c) 2019 Serhiy Mytrovtsiy.
import AppKit
import Combine
import CoreWLAN
import IOKit.ps
import SystemConfiguration

struct Volume {
    var name: String
    var total: Double
    var free: Double
}

struct ProcessUsage {
    var pid: pid_t
    var name: String
    var value: Double
    var text: String
}

struct Fan {
    var rpm: Double
    var min: Double
    var max: Double
}

struct Battery {
    var level = 0
    var onAC = true
    var charging = false
    var minutesLeft: Int?
    var health = 0
    var cycles = 0
    var capacity = 0
    var designCapacity = 0
    var temperature = 0.0
    var voltage = 0.0
    var amperage = 0
    var adapterWatts: Int?
}

struct Power {
    var system: Double?
    var cpu = 0.0
    var gpu = 0.0
    var ane = 0.0
    var ram = 0.0
}

/// Cheap metrics, refreshed on every tick.
struct Snapshot {
    var cpuUser = 0.0
    var cpuSystem = 0.0
    var cpu: Double { cpuUser + cpuSystem }
    var cores: [Double] = []
    var load: [Double] = [0, 0, 0]

    var gpu: Double?
    var gpuRender = 0.0
    var gpuTiler = 0.0
    var gpuName = ""
    var gpuMemory = 0.0

    var ramTotal = Double(ProcessInfo.processInfo.physicalMemory)
    var ramApp = 0.0
    var ramWired = 0.0
    var ramCompressed = 0.0
    var ramCache = 0.0
    var ramUsed: Double { ramApp + ramWired + ramCompressed }
    var ram: Double { ramUsed / ramTotal }
    var swap = 0.0
    var pressure = 1

    var volumes: [Volume] = []
    var diskRead = 0.0
    var diskWrite = 0.0

    var netIn = 0.0
    var netOut = 0.0
    var totalIn = 0.0
    var totalOut = 0.0

    var battery: Battery?

    var cpuTemperatures: [Double] = []
    var gpuTemperatures: [Double] = []
    var otherTemperatures: [(name: String, value: Double)] = []
    var fans: [Fan] = []
    var power = Power()

    var cpuTemperature: Double? { average(cpuTemperatures) }
    var gpuTemperature: Double? { average(gpuTemperatures) }

    private func average(_ v: [Double]) -> Double? {
        v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}

struct Connection {
    var rows: [(String, String)] = []
    var latency: String?
}

struct BluetoothDevice {
    var name: String
    var battery: String
}

/// Costly metrics, read only while the page that shows them is open.
struct Details {
    var processes: [Page: [ProcessUsage]] = [:]
    var frequency: (e: Double?, p: Double?) = (nil, nil)
    var diskHealth: DiskHealth?
    var connection = Connection()
    var bluetooth: [BluetoothDevice]?
    var bluetoothPaired: [String] = []
}

struct History {
    static let length = 60
    private(set) var series: [String: [Double]] = [:]
    subscript(_ key: String) -> [Double] { series[key] ?? [] }
    mutating func add(_ key: String, _ value: Double) {
        series[key, default: []].append(value)
        if series[key]!.count > History.length { series[key]!.removeFirst() }
    }
}

final class Monitor: ObservableObject {
    static let interval = 2.0

    @Published private(set) var now = Snapshot()
    @Published private(set) var details = Details()
    private(set) var history = History()

    /// The page on screen, nil while the panel is hidden. Main thread only.
    var page: Page? {
        didSet {
            guard page != oldValue else { return }
            let page = page
            queue.async { [self] in
                visiblePage = page
            }
            Admin.shared.wantsPower = page == .sensors
            Music.shared.isActive = page != nil && !Page.music.isHidden
            if page != nil { refreshDetails() }
        }
    }

    private let queue = DispatchQueue(label: "keepup.metrics", qos: .utility)
    private let slowQueue = DispatchQueue(label: "keepup.details", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var slowBusy = false

    // Confined to `queue`.
    private var state = Snapshot()
    private var visiblePage: Page?
    private var tick = 0
    private var lastTime: TimeInterval = 0
    private var previousCores: [(busy: UInt32, total: UInt32)] = []
    private var previousTotals: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    private var previousDisk: (read: UInt64, write: UInt64)?
    private var previousNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private let smc = SMC()
    private let energy = EnergyReport(group: "Energy Model", subgroup: nil)

    // Confined to `slowQueue`.
    private lazy var coreStates = EnergyReport(
        group: "CPU Stats", subgroup: "CPU Core Performance States")
    private var previousBytes: (page: Page, time: TimeInterval, bytes: [pid_t: (Double, Double)])?
    private var healthRead: TimeInterval = -.infinity
    private var bluetoothRead: TimeInterval = -.infinity

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Monitor.interval, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
        self.timer = timer
    }

    private func sample() {
        let time = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0.1, time - lastTime)
        lastTime = time

        readCPU()
        readGPU()
        readMemory()
        readDisk(elapsed)
        readNetwork(elapsed)
        if tick % 5 == 0 || visiblePage == .battery { readBattery() }
        if tick % 15 == 0 { readVolumes() }
        readSensors()
        tick += 1

        let snapshot = state
        DispatchQueue.main.async { [self] in
            history.add("cpu", snapshot.cpu)
            history.add("gpu", snapshot.gpu ?? 0)
            history.add("ram", snapshot.ram)
            history.add("read", snapshot.diskRead)
            history.add("write", snapshot.diskWrite)
            history.add("in", snapshot.netIn)
            history.add("out", snapshot.netOut)
            history.add("temp", snapshot.cpuTemperature ?? 0)
            history.add("power", snapshot.power.system ?? 0)
            now = snapshot
            refreshDetails()
        }
    }

    // MARK: - CPU

    private func readCPU() {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var size: mach_msg_type_number_t = 0
        if host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS,
            let info
        {
            var current: [(busy: UInt32, total: UInt32)] = []
            for core in 0..<Int(count) {
                let base = core * Int(CPU_STATE_MAX)
                func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(state)]) }
                let busy = ticks(CPU_STATE_USER) &+ ticks(CPU_STATE_SYSTEM) &+ ticks(CPU_STATE_NICE)
                current.append((busy, busy &+ ticks(CPU_STATE_IDLE)))
            }
            if previousCores.count == current.count {
                state.cores = zip(current, previousCores).map { now, old in
                    let total = now.total &- old.total
                    return total == 0 ? 0 : min(1, Double(now.busy &- old.busy) / Double(total))
                }
            }
            previousCores = current
            vm_deallocate(
                mach_task_self_, vm_address_t(bitPattern: info),
                vm_size_t(Int(size) * MemoryLayout<integer_t>.stride))
        }

        var load = host_cpu_load_info()
        if statistics(&load, { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &$1) }) {
            let t = load.cpu_ticks
            if let old = previousTotals {
                let user = Double(t.0 &- old.user) + Double(t.3 &- old.nice)
                let system = Double(t.1 &- old.system)
                let total = user + system + Double(t.2 &- old.idle)
                if total > 0 {
                    state.cpuUser = user / total
                    state.cpuSystem = system / total
                }
            }
            previousTotals = (t.0, t.1, t.2, t.3)
        }
        getloadavg(&state.load, 3)
    }

    private let host = mach_host_self()

    private func statistics<T>(
        _ value: inout T,
        _ call: (UnsafeMutablePointer<integer_t>, inout mach_msg_type_number_t) -> kern_return_t
    ) -> Bool {
        let words = MemoryLayout<T>.size / MemoryLayout<integer_t>.size
        var size = mach_msg_type_number_t(words)
        return withUnsafeMutablePointer(to: &value) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) { call($0, &size) }
        } == KERN_SUCCESS
    }

    // MARK: - GPU

    private func readGPU() {
        state.gpu = nil
        eachService("IOAccelerator") { gpu in
            guard let stats = property(gpu, "PerformanceStatistics") as? [String: Any],
                let used = stats["Device Utilization %"] as? Int ?? stats["GPU Activity(%)"]
                    as? Int,
                Double(used) / 100 >= state.gpu ?? 0
            else { return }
            state.gpu = min(1, Double(used) / 100)
            state.gpuRender = Double(stats["Renderer Utilization %"] as? Int ?? 0) / 100
            state.gpuTiler = Double(stats["Tiler Utilization %"] as? Int ?? 0) / 100
            state.gpuMemory = Double(stats["In use system memory"] as? Int ?? 0)
            if state.gpuName.isEmpty {
                let cores = (property(gpu, "gpu-core-count") as? Int).map { ", ядер: \($0)" } ?? ""
                state.gpuName = (property(gpu, "model") as? String ?? "GPU") + cores
            }
        }
    }

    // MARK: - Memory

    private func readMemory() {
        var vm = vm_statistics64()
        guard statistics(&vm, { host_statistics64(host, HOST_VM_INFO64, $0, &$1) }) else { return }
        let page = Double(vm_kernel_page_size)
        let wired = Double(vm.wire_count) * page
        let compressed = Double(vm.compressor_page_count) * page
        let cache = Double(vm.purgeable_count + vm.external_page_count) * page
        let resident = Double(vm.active_count + vm.inactive_count + vm.speculative_count) * page
        state.ramWired = wired
        state.ramCompressed = compressed
        state.ramCache = cache
        state.ramApp = max(0, resident - cache)

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            state.swap = Double(swap.xsu_used)
        }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            state.pressure = Int(level)
        }
    }

    // MARK: - Disk

    private func readVolumes() {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        let urls =
            FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        state.volumes = urls.compactMap { url in
            guard url.path == "/" || url.path.hasPrefix("/Volumes/"),
                let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity,
                total > 0
            else { return nil }
            let important = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
            return Volume(
                name: v.volumeName ?? url.lastPathComponent, total: Double(total),
                free: important > 0 ? important : Double(v.volumeAvailableCapacity ?? 0))
        }
    }

    private func readDisk(_ elapsed: Double) {
        var read: UInt64 = 0
        var write: UInt64 = 0
        eachService("IOBlockStorageDriver") { driver in
            // Mounted disk images sit on the real disk and would be counted twice.
            let device =
                IORegistryEntrySearchCFProperty(
                    driver, kIOServicePlane, "Protocol Characteristics" as CFString,
                    kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
                as? [String: Any]
            guard device?["Physical Interconnect"] as? String != "Virtual Interface",
                let stats = property(driver, "Statistics") as? [String: Any]
            else { return }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        // Totals drop when a disk is unplugged.
        if let old = previousDisk, read >= old.read, write >= old.write {
            state.diskRead = Double(read - old.read) / elapsed
            state.diskWrite = Double(write - old.write) / elapsed
        }
        previousDisk = (read, write)
    }

    // MARK: - Network

    private func readNetwork(_ elapsed: Double) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }

        var current: [String: (rx: UInt32, tx: UInt32)] = [:]
        var rx = 0.0
        var tx = 0.0
        var next = head
        while let ptr = next {
            next = ptr.pointee.ifa_next
            // Only physical interfaces: VPN traffic would otherwise be counted twice.
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en"),
                let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                let raw = ptr.pointee.ifa_data
            else { continue }
            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (data.ifi_ibytes, data.ifi_obytes)
            // Counters are 32-bit: they wrap at 4 GB and reset when an interface restarts.
            if let prev = previousNet[name] {
                if data.ifi_ibytes >= prev.rx { rx += Double(data.ifi_ibytes - prev.rx) }
                if data.ifi_obytes >= prev.tx { tx += Double(data.ifi_obytes - prev.tx) }
            }
        }
        previousNet = current
        state.netIn = rx / elapsed
        state.netOut = tx / elapsed
        state.totalIn += rx
        state.totalOut += tx
    }

    // MARK: - Battery

    private func readBattery() {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        let source = list.lazy.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }.first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        guard let source else {
            state.battery = nil
            return
        }
        var battery = Battery()
        battery.level = source[kIOPSCurrentCapacityKey] as? Int ?? 0
        battery.onAC = source[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        battery.charging = source[kIOPSIsChargingKey] as? Bool ?? false
        let key = battery.onAC ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
        if let minutes = source[key] as? Int, minutes > 0 { battery.minutesLeft = minutes }
        eachService("AppleSmartBattery") { entry in
            func int(_ key: String) -> Int? { property(entry, key) as? Int }
            // macOS 27 keeps these only inside BatteryData; the top-level MaxCapacity is a percent.
            let data = property(entry, "BatteryData") as? [String: Any]
            battery.cycles = int("CycleCount") ?? 0
            battery.designCapacity = int("DesignCapacity") ?? data?["DesignCapacity"] as? Int ?? 0
            battery.capacity =
                int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity")
                ?? data?["NominalChargeCapacity"] as? Int ?? data?["FullChargeCapacity"] as? Int
                ?? 0
            if battery.designCapacity > 0 {
                battery.health = min(
                    100,
                    Int((100 * Double(battery.capacity) / Double(battery.designCapacity)).rounded())
                )
            }
            battery.temperature =
                int("Temperature").map { Double($0) / 100 } ?? smc.value("TB1T") ?? 0
            battery.voltage = Double(int("Voltage") ?? 0) / 1000
            battery.amperage = int("Amperage") ?? 0
        }
        if battery.onAC,
            let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue()
                as? [String: Any]
        {
            battery.adapterWatts = adapter[kIOPSPowerAdapterWattsKey] as? Int
        }
        state.battery = battery
    }

    // MARK: - Sensors

    private func readSensors() {
        func temperatures(_ keys: [String]) -> [Double] {
            // Idle cores report nonsense values close to zero.
            keys.compactMap { smc.value($0) }.filter { $0 >= 10 && $0 <= 120 }
        }
        state.cpuTemperatures = temperatures(SensorKeys.cpu)
        state.fans = (0..<Int(smc.value("FNum") ?? 0)).map {
            Fan(
                rpm: smc.value("F\($0)Ac") ?? 0, min: smc.value("F\($0)Mn") ?? 0,
                max: smc.value("F\($0)Mx") ?? 0)
        }
        state.power.system = smc.value("PSTR").flatMap { $0 > 0 ? $0 : nil }
        guard visiblePage == .sensors || visiblePage == .gpu || visiblePage == .cpu else { return }
        state.gpuTemperatures = temperatures(SensorKeys.gpu)
        state.otherTemperatures = SensorKeys.other.compactMap { key, name in
            smc.value(key).flatMap { $0 > 0 && $0 < 120 ? (name, $0) : nil }
        }
        guard let (items, seconds) = energy.delta() else { return }
        for item in items {
            let name = EnergyReport.name(item)
            let watts = EnergyReport.joules(item) / seconds
            if name.hasSuffix("CPU Energy") {
                state.power.cpu = watts
            } else if name.hasSuffix("GPU Energy") {
                state.power.gpu = watts
            } else if name.hasPrefix("ANE") {
                state.power.ane = watts
            } else if name.hasPrefix("DRAM") {
                state.power.ram = watts
            }
        }
    }

    // MARK: - Details

    private func refreshDetails() {
        guard let page, !slowBusy else { return }
        slowBusy = true
        slowQueue.async { [self] in
            let update = readDetails(page)
            DispatchQueue.main.async { [self] in
                slowBusy = false
                if let update { update(&details) }
            }
        }
    }

    private func readDetails(_ page: Page) -> ((inout Details) -> Void)? {
        let time = ProcessInfo.processInfo.systemUptime
        switch page {
        case .cpu:
            let list = topCPU()
            let frequency = readFrequency()
            return {
                $0.processes[.cpu] = list
                if let frequency { $0.frequency = frequency }
            }
        case .memory:
            let list = topMemory()
            return { $0.processes[.memory] = list }
        case .disk:
            let list = rates(.disk, diskBytes())
            var health: DiskHealth?
            if time - healthRead > 60 {
                healthRead = time
                health = readDiskHealth()
            }
            return {
                if let list { $0.processes[.disk] = list }
                if let health { $0.diskHealth = health }
            }
        case .network:
            let list = rates(.network, networkBytes())
            let connection = readConnection()
            return {
                if let list { $0.processes[.network] = list }
                $0.connection = connection
            }
        case .battery:
            let list = topEnergy()
            return { $0.processes[.battery] = list }
        case .bluetooth:
            guard time - bluetoothRead > 5 else { return nil }
            bluetoothRead = time
            let devices = readBluetooth()
            return {
                $0.bluetooth = devices.connected
                $0.bluetoothPaired = devices.paired
            }
        case .overview, .files, .music, .trackpad, .gpu, .sensors, .clock, .phone, .cabinet,
            .settings:
            return nil
        }
    }

    private func run(_ path: String, _ arguments: [String]) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.environment = ["LC_ALL": "en_US.UTF-8"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return "" }
        let timeout = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        timeout.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    private func appName(_ pid: pid_t, _ fallback: String) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? fallback
    }

    private func topCPU() -> [ProcessUsage] {
        run("/bin/ps", ["-Aceo", "pid,pcpu,comm", "-r"]).split(separator: "\n").dropFirst()
            .prefix(ProcessTable.rows).compactMap { line in
                let parts = line.split(
                    separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                guard parts.count == 3, let pid = pid_t(parts[0]), let value = Double(parts[1])
                else { return nil }
                return ProcessUsage(
                    pid: pid, name: appName(pid, String(parts[2])), value: value,
                    text: String(format: "%.1f%%", value))
            }
    }

    /// Rows of `top` whose last column is the metric and the first one is the pid.
    private func topRows(_ output: Substring) -> [(pid: pid_t, name: String, value: Substring)] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count >= 3, let pid = pid_t(parts[0].filter(\.isNumber)),
                parts[0].first?.isNumber == true, let last = parts.last
            else { return nil }
            return (pid, parts[1..<(parts.count - 1)].joined(separator: " "), last)
        }
    }

    private func topMemory() -> [ProcessUsage] {
        let output = run(
            "/usr/bin/top",
            ["-l", "1", "-o", "mem", "-n", "\(ProcessTable.rows)", "-stats", "pid,command,mem"])
        return topRows(output[...]).compactMap { pid, name, raw in
            guard let number = Double(raw.filter { $0.isNumber || $0 == "." }) else { return nil }
            let scale: [Character: Double] = ["K": 1024, "M": 1_048_576, "G": 1_073_741_824]
            let bytes = number * (raw.last(where: \.isLetter).flatMap { scale[$0] } ?? 1)
            return ProcessUsage(
                pid: pid, name: appName(pid, name), value: bytes, text: Format.bytes(bytes))
        }
    }

    private func topEnergy() -> [ProcessUsage] {
        let output = run(
            "/usr/bin/top",
            [
                "-l", "2", "-o", "power", "-n", "\(ProcessTable.rows)", "-stats",
                "pid,command,power",
            ])
        // The first sample has no baseline, only the second one is meaningful.
        guard let header = output.range(of: "\nPID ", options: .backwards) else { return [] }
        return topRows(output[header.upperBound...]).compactMap { pid, name, raw in
            guard let value = Double(raw) else { return nil }
            return ProcessUsage(
                pid: pid, name: appName(pid, name), value: value,
                text: String(format: "%.1f", value))
        }
    }

    private func diskBytes() -> [pid_t: (name: String, bytes: (Double, Double))] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var result: [pid_t: (name: String, bytes: (Double, Double))] = [:]
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var usage = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard status == 0 else { continue }  // other users' processes are off limits
            var name = [CChar](repeating: 0, count: 256)
            proc_name(pid, &name, 256)
            result[pid] = (
                String(cString: name),
                (Double(usage.ri_diskio_bytesread), Double(usage.ri_diskio_byteswritten))
            )
        }
        return result
    }

    private func networkBytes() -> [pid_t: (name: String, bytes: (Double, Double))] {
        let hidden =
            "time,interface,state,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch"
        var result: [pid_t: (name: String, bytes: (Double, Double))] = [:]
        for line in run("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-k", hidden])
            .split(separator: "\n").dropFirst()
        {
            let parts = line.split(separator: ",")
            guard parts.count >= 3, let received = Double(parts[1]), let sent = Double(parts[2]),
                let dot = parts[0].lastIndex(of: "."),
                let pid = pid_t(parts[0][parts[0].index(after: dot)...])
            else { continue }
            result[pid] = (String(parts[0][..<dot]), (received, sent))
        }
        return result
    }

    /// Turns lifetime byte counters into the busiest processes; nil until there is a baseline.
    private func rates(
        _ page: Page, _ current: [pid_t: (name: String, bytes: (Double, Double))]
    ) -> [ProcessUsage]? {
        let time = ProcessInfo.processInfo.systemUptime
        defer { previousBytes = (page, time, current.mapValues(\.bytes)) }
        guard let old = previousBytes, old.page == page, time - old.time < 10, time > old.time
        else { return nil }
        let list: [(pid_t, String, Double, Double)] = current.compactMap { pid, item in
            guard let before = old.bytes[pid] else { return nil }
            let first = max(0, item.bytes.0 - before.0) / (time - old.time)
            let second = max(0, item.bytes.1 - before.1) / (time - old.time)
            return first + second >= 1 ? (pid, item.name, first, second) : nil
        }
        return list.sorted { $0.2 + $0.3 > $1.2 + $1.3 }.prefix(ProcessTable.rows).map {
            ProcessUsage(
                pid: $0.0, name: appName($0.0, $0.1), value: $0.2 + $0.3,
                text: "↓\(Format.short($0.2))  ↑\(Format.short($0.3))")
        }
    }

    private func readFrequency() -> (e: Double?, p: Double?)? {
        guard !CPUInfo.steps.p.isEmpty, let (items, _) = coreStates.delta() else { return nil }
        func average(_ prefix: String, _ table: [Double]) -> Double? {
            let all = items.filter { EnergyReport.name($0).contains(prefix) }
                .compactMap { EnergyReport.frequency($0, table: table) }
            return all.isEmpty ? nil : all.reduce(0, +) / Double(all.count)
        }
        return (average("ECPU", CPUInfo.steps.e), average("PCPU", CPUInfo.steps.p))
    }

    private func readConnection() -> Connection {
        var connection = Connection()
        let global =
            SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard let interface = global?["PrimaryInterface"] as? String else {
            connection.rows = [("Состояние", "нет сети")]
            return connection
        }
        let wifi = CWWiFiClient.shared().interface(withName: interface)
        let kind = wifi != nil ? "Wi-Fi" : interface.hasPrefix("utun") ? "VPN" : "Кабель"
        connection.rows.append(("Подключение", "\(kind) (\(interface))"))
        if let wifi {
            // macOS hides the network name from apps without location access.
            if let name = wifi.ssid() { connection.rows.append(("Сеть", name)) }
            connection.rows.append(("Сигнал", "\(wifi.rssiValue()) дБм"))
            connection.rows.append(("Скорость Wi-Fi", "\(Int(wifi.transmitRate())) Мбит/с"))
            if let channel = wifi.wlanChannel() {
                let band: [CWChannelBand: String] = [
                    .band2GHz: "2,4 ГГц", .band5GHz: "5 ГГц", .band6GHz: "6 ГГц",
                ]
                let suffix = band[channel.channelBand].map { " (\($0))" } ?? ""
                connection.rows.append(("Канал", "\(channel.channelNumber)\(suffix)"))
            }
        }
        let address =
            SCDynamicStoreCopyValue(nil, "State:/Network/Interface/\(interface)/IPv4" as CFString)
            as? [String: Any]
        if let ip = (address?["Addresses"] as? [String])?.first {
            connection.rows.append(("Локальный IP", ip))
        }
        if let router = global?["Router"] as? String { connection.rows.append(("Роутер", router)) }

        let ping = run("/sbin/ping", ["-c", "1", "-t", "2", "1.1.1.1"])
        if let range = ping.range(of: #"time=[\d.]+"#, options: .regularExpression),
            let ms = Double(ping[range].dropFirst(5))
        {
            connection.latency = String(format: "%.0f мс", ms)
        } else {
            connection.latency = "нет ответа"
        }
        return connection
    }

    private func readBluetooth() -> (connected: [BluetoothDevice], paired: [String]) {
        var levels: [String: String] = [:]
        eachService("AppleDeviceManagementHIDEventService") { device in
            guard property(device, "BluetoothDevice") as? Bool == true,
                let name = property(device, "Product") as? String,
                let level = property(device, "BatteryPercent") as? Int
            else { return }
            levels[name] = "\(level)%"
        }
        let output = run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
        let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
        let root = (json?["SPBluetoothDataType"] as? [[String: Any]])?.first
        let connected = root?["device_connected"] as? [[String: [String: Any]]] ?? []
        for (name, info) in connected.flatMap({ $0 }) {
            let parts = [
                ("device_batteryLevelMain", ""), ("device_batteryLevelLeft", "Л "),
                ("device_batteryLevelRight", "П "), ("device_batteryLevelCase", "Кейс "),
            ].compactMap { key, title in (info[key] as? String).map { title + $0 } }
            if !parts.isEmpty || levels[name] == nil {
                levels[name] = parts.isEmpty ? "подключено" : parts.joined(separator: "  ")
            }
        }
        let paired = (root?["device_not_connected"] as? [[String: Any]] ?? []).flatMap(\.keys)
        return (
            levels.sorted { $0.key < $1.key }.map {
                BluetoothDevice(name: $0.key, battery: $0.value)
            }, paired.filter { levels[$0] == nil }.sorted()
        )
    }
}

enum Format {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    static func bytes(_ v: Double) -> String {
        let units: [(Double, String, String)] = [
            (1_099_511_627_776, "%.2f", "ТБ"), (1_073_741_824, "%.1f", "ГБ"),
            (1_048_576, "%.0f", "МБ"),
        ]
        for (size, format, unit) in units where v >= size {
            return String(format: format, v / size) + " " + unit
        }
        return String(format: "%.0f КБ", v / 1024)
    }

    /// Storage makers and Finder count in powers of ten.
    static func disk(_ v: Double) -> String {
        v >= 1e12 ? String(format: "%.2f ТБ", v / 1e12) : String(format: "%.0f ГБ", v / 1e9)
    }

    /// Fits the menu bar: at most five characters.
    static func short(_ v: Double) -> String {
        if v >= 1_073_741_824 { return String(format: "%.1fГ", v / 1_073_741_824) }
        if v >= 10_485_760 { return String(format: "%.0fМ", v / 1_048_576) }
        if v >= 1_048_576 { return String(format: "%.1fМ", v / 1_048_576) }
        return String(format: "%.0fК", v / 1024)
    }

    static func minutes(_ m: Int) -> String { m >= 60 ? "\(m / 60) ч \(m % 60) мин" : "\(m) мин" }
}
