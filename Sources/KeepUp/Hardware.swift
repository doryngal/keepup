// Low-level hardware access. SMC protocol, sensor keys, IOReport and NVMe SMART handling are
// adapted from Stats (https://github.com/exelban/stats), MIT, (c) 2019 Serhiy Mytrovtsiy.
import CPrivate
import Foundation
import IOKit

func sysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    sysctlbyname(name, &buffer, &size, nil, 0)
    return String(cString: buffer)
}

/// Calls `body` with the properties of every IOKit service of the class.
func eachService(_ className: String, _ body: (io_registry_entry_t) -> Void) {
    var iterator: io_iterator_t = 0
    guard
        IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS
    else { return }
    defer { IOObjectRelease(iterator) }
    while case let service = IOIteratorNext(iterator), service != 0 {
        body(service)
        IOObjectRelease(service)
    }
}

func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue()
}

// MARK: - SMC

final class SMC {
    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var attributes: UInt8 = 0
    }
    private struct Limits {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpu: UInt32 = 0
        var gpu: UInt32 = 0
        var memory: UInt32 = 0
    }
    private struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }
    // The kernel rejects calls unless this is laid out exactly like its own 80-byte struct.
    private struct Message {
        var key: UInt32 = 0
        var version = Version()
        var limits = Limits()
        var info = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private var connection: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo?] = [:]

    init() {
        eachService("AppleSMC") { service in
            if connection == 0 { IOServiceOpen(service, mach_task_self_, 0, &connection) }
        }
    }
    deinit { if connection != 0 { IOServiceClose(connection) } }

    private func call(_ input: inout Message) -> Message? {
        var output = Message()
        var size = MemoryLayout<Message>.stride
        let status = IOConnectCallStructMethod(
            connection, 2, &input, MemoryLayout<Message>.stride, &output, &size)
        return status == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    private func prepare(_ key: String) -> (input: Message, info: KeyInfo)? {
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var input = Message()
        input.key = code
        if infoCache[code] == nil {
            input.command = 9
            infoCache[code] = .some(call(&input)?.info)
        }
        guard let info = infoCache[code] ?? nil else { return nil }
        input.info.dataSize = info.dataSize
        return (input, info)
    }

    /// Needs root. The value must have exactly the size the key expects.
    func write(_ key: String, _ bytes: [UInt8]) -> Bool {
        guard case (var input, let info)? = prepare(key), info.dataSize == bytes.count else { return false }
        input.command = 6
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: bytes) }
        return call(&input) != nil
    }

    func value(_ key: String) -> Double? {
        guard case (var input, let info)? = prepare(key) else { return nil }
        input.command = 5
        guard let output = call(&input) else { return nil }
        let b = withUnsafeBytes(of: output.bytes) { [UInt8]($0) }
        let type = String(
            decoding: [24, 16, 8, 0].map { UInt8(info.dataType >> $0 & 0xff) }, as: UTF8.self)
        let word = Int(b[0]) << 8 | Int(b[1])
        switch type {
        case "ui8 ": return Double(b[0])
        case "ui16": return Double(word)
        case "ui32": return Double(word << 16 | Int(b[2]) << 8 | Int(b[3]))
        case "flt ":
            let value = b.withUnsafeBytes { Double($0.load(as: Float.self)) }
            return value.isFinite ? value : nil
        case "fpe2": return Double(word >> 2)
        case "sp78": return Double(Int16(truncatingIfNeeded: word)) / 256
        default: return nil
        }
    }
}

// MARK: - Sensor keys

enum SensorKeys {
    private static let brand = sysctlString("machdep.cpu.brand_string")
    static let generation: Int? = {
        guard let range = brand.range(of: #"M\d+"#, options: .regularExpression) else { return nil }
        return Int(brand[range].dropFirst())
    }()

    static let cpu: [String] =
        [
            1: ["Tp09", "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"],
            2: [
                "Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b",
                "Tp0f", "Tp0j",
            ],
            3: [
                "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
                "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
            ],
            4: [
                "Te05", "Te09", "Te0H", "Te0S", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y",
                "Tp0b", "Tp0e",
            ],
            5: [
                "Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0R", "Tp0U", "Tp0X",
                "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y",
            ],
            6: [
                "Tp0j", "Tp0g", "Tp09", "Tp07", "Tp0m", "Tp0L", "Tp0I", "Tp0d", "Tp0E", "Tp0G",
                "Tp0b", "Tp05", "Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i",
            ],
        ][generation ?? 0] ?? ["TC0D", "TC0E", "TC0F", "TC0P", "TC0H"]

    static let gpu: [String] =
        [
            1: ["Tg05", "Tg0D", "Tg0L", "Tg0T"],
            2: ["Tg0f", "Tg0j"],
            3: ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"],
            4: ["Tg0G", "Tg0H", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"],
            5: ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j"],
            6: ["Tg07", "Tg09", "Tg0a", "Tg0b", "Tg0c", "Tg0d", "Tg1g", "Tg1h"],
        ][generation ?? 0] ?? ["TG0D", "TG0H", "TG0P"]

    static let other: [(key: String, name: String)] = [
        ("TH0x", "Накопитель"), ("TB1T", "Батарея 1"), ("TB2T", "Батарея 2"),
        ("TW0P", "Wi-Fi модуль"), ("TaLP", "Воздух слева"), ("TaRF", "Воздух справа"),
    ]
}

// MARK: - IOReport

/// One IOReport channel group; `delta` covers the time since the previous call.
final class EnergyReport {
    private var channels: CFMutableDictionary?
    private var subscription: IOReportSubscriptionRef?
    private var previous: (sample: CFDictionary, time: TimeInterval)?

    init(group: String, subgroup: String?) {
        guard
            let found = IOReportCopyChannelsInGroup(
                group as CFString, subgroup as CFString?, 0, 0, 0)?.takeRetainedValue()
        else { return }
        channels = CFDictionaryCreateMutableCopy(nil, 0, found)
        var subscribed: Unmanaged<CFMutableDictionary>?
        subscription = IOReportCreateSubscription(nil, channels, &subscribed, 0, nil)
        subscribed?.release()
    }

    /// Nil on the first call and after a pause, when an average would be misleading.
    func delta() -> (items: [CFDictionary], seconds: Double)? {
        guard let subscription, let channels,
            let sample = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue()
        else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previous = (sample, now) }
        guard let previous, now > previous.time, now - previous.time < 8,
            let diff = IOReportCreateSamplesDelta(previous.sample, sample, nil)?
                .takeRetainedValue() as? [String: Any],
            let items = diff["IOReportChannels"] as? [CFDictionary]
        else { return nil }
        return (items, now - previous.time)
    }

    static func name(_ item: CFDictionary) -> String {
        IOReportChannelGetChannelName(item)?.takeUnretainedValue() as String? ?? ""
    }

    static func joules(_ item: CFDictionary) -> Double {
        let raw = Double(IOReportSimpleGetIntegerValue(item, 0))
        let unit = IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as String? ?? ""
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "mJ": return raw / 1e3
        case "uJ": return raw / 1e6
        case "nJ": return raw / 1e9
        default: return raw
        }
    }

    /// Average MHz over the active states of one core.
    static func frequency(_ item: CFDictionary, table: [Double]) -> Double? {
        let states = (0..<IOReportStateGetCount(item)).map {
            (
                IOReportStateGetNameForIndex(item, $0)?.takeUnretainedValue() as String? ?? "",
                Double(IOReportStateGetResidency(item, $0))
            )
        }.filter { !["IDLE", "DOWN", "OFF"].contains($0.0) }
        guard states.count == table.count, let lowest = table.min() else { return nil }
        let active = states.reduce(0) { $0 + $1.1 }
        guard active > 0 else { return lowest }
        return zip(states, table).reduce(0) { $0 + $1.0.1 / active * $1.1 }
    }
}

enum CPUInfo {
    static let booted: Date = {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &time, &size, nil, 0)
        return Date(timeIntervalSince1970: Double(time.tv_sec))
    }()

    /// Cluster letter ("E" or "P") of every logical core, empty when the Mac does not report it.
    static let clusters: [String] = {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [] }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [Int: String] = [:]
        while case let core = IOIteratorNext(iterator), core != 0 {
            defer { IOObjectRelease(core) }
            guard let type = property(core, "cluster-type") as? Data,
                let index = property(core, "logical-cpu-id") as? Int
            else { continue }
            found[index] = String(decoding: type.prefix(1), as: UTF8.self)
        }
        return found.sorted { $0.key < $1.key }.map(\.value)
    }()

    /// Frequency steps in MHz. Macs newer than M4 lay the tables out differently.
    static let steps: (e: [Double], p: [Double]) = {
        guard let generation = SensorKeys.generation, generation <= 4 else { return ([], []) }
        var result: (e: [Double], p: [Double]) = ([], [])
        var iterator: io_iterator_t = 0
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("pmgr"), &iterator)
        defer { IOObjectRelease(iterator) }
        func table(_ entry: io_registry_entry_t, _ key: String) -> [Double] {
            guard let data = property(entry, key) as? Data else { return [] }
            return stride(from: 0, to: data.count - 7, by: 8).compactMap { offset in
                let raw = data.withUnsafeBytes {
                    Double($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                }
                return raw == 0 ? nil : raw / (raw > 1e8 ? 1e6 : 1e3)  // Hz before M4, kHz since
            }
        }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let e = table(entry, "voltage-states1-sram")
            let p = table(entry, "voltage-states5-sram")
            if !e.isEmpty { result.e = e }
            if !p.isEmpty { result.p = p }
        }
        return result
    }()
}

// MARK: - SSD health

struct DiskHealth {
    var life = 0
    var temperature = 0
    var read = 0.0
    var written = 0.0
    var hours = 0
    var powerCycles = 0
}

func readDiskHealth() -> DiskHealth? {
    func uuid(_ s: String) -> CFUUID { CFUUIDCreateFromString(nil, s as CFString) }
    var health: DiskHealth?
    eachService("IOBlockStorageDevice") { device in
        guard health == nil, property(device, "NVMe SMART Capable") as? Bool == true else { return }
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard
            IOCreatePlugInInterfaceForService(
                device, uuid("AA0FA6F9-C2D6-457F-B10B-59A13253292F"),
                uuid("C244E858-109C-11D4-91D4-0050E4C6426F"), &plugin, &score) == kIOReturnSuccess,
            let plugin
        else { return }
        defer { IODestroyPlugInInterface(plugin) }
        var smart: UnsafeMutablePointer<UnsafeMutablePointer<IONVMeSMARTInterface>?>?
        let status = withUnsafeMutablePointer(to: &smart) {
            $0.withMemoryRebound(to: LPVOID?.self, capacity: 1) {
                plugin.pointee?.pointee.QueryInterface(
                    plugin, CFUUIDGetUUIDBytes(uuid("CCD1DB19-FD9A-4DAF-BF95-12454B230AB6")), $0)
            }
        }
        guard status == S_OK, let smart, let interface = smart.pointee else { return }
        defer { _ = interface.pointee.Release(smart) }
        var log = nvme_smart_log()
        guard interface.pointee.SMARTReadData(smart, &log) == kIOReturnSuccess else { return }
        let readUnits = withUnsafeBytes(of: log.data_units_read) {
            Double($0.loadUnaligned(as: UInt64.self))
        }
        let writtenUnits = withUnsafeBytes(of: log.data_units_written) {
            Double($0.loadUnaligned(as: UInt64.self))
        }
        health = DiskHealth(
            life: max(0, 100 - Int(log.percent_used)),
            temperature: (Int(log.temperature.1) << 8 | Int(log.temperature.0)) - 273,
            read: readUnits * 512_000, written: writtenUnits * 512_000,
            hours: Int(log.power_on_hours.0), powerCycles: Int(log.power_cycles.0))
    }
    return health
}
