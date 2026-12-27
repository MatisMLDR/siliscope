import Foundation
import IOKit
import Darwin

enum ThermalCondition: Sendable {
    case normal, elevated, serious, critical, unknown

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .normal
        case .fair: self = .elevated
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .normal: "Normal"
        case .elevated: "Elevated"
        case .serious: "Serious"
        case .critical: "Critical"
        case .unknown: "Unavailable"
        }
    }
}

struct TemperatureSnapshot: Sendable {
    var cpu: Double?
    var gpu: Double?
    var battery: Double?
    var ssd: Double?
    /// Ambient air near the lid (TAOL): air, not the surface of the case.
    var ambient: Double?
    var airflowLeft: Double?
    var airflowRight: Double?
    var wifi: Double?
    var condition: ThermalCondition = .unknown
    var performance: Double?
    var efficiency: Double?
    var superCPU: Double?
    var cpuMaximum: Double?
    var gpuMaximum: Double?
    var cpuSensors: [TemperatureReading] = []
    var gpuSensors: [TemperatureReading] = []
    var sensors: [TemperatureReading] = []
    var calibrations: [TemperatureReading] = []
}

enum TemperatureGroup: String, CaseIterable, Sendable {
    case performance = "CPU performance", efficiency = "CPU efficiency", superCPU = "CPU super"
    case cpu = "CPU", gpu = "GPU", memory = "Memory", battery = "Battery", storage = "Storage"
    case soc = "SoC", ane = "Neural Engine", isp = "Image signal processor"
    case power = "Power management", system = "System", unknown = "Unidentified sensors"
}

struct TemperatureReading: Identifiable, Sendable {
    enum Source: String, Sendable { case smc = "SMC", hid = "HID" }
    let key: String
    let name: String
    let group: TemperatureGroup
    let source: Source
    let celsius: Double
    var id: String { "\(source.rawValue):\(key)" }
}

/// Owned by the Sampler actor only. The private interfaces stay optional.
final class TemperatureSampler {
    private let smc = SMCReader()
    private let chipName: String
    private let catalog: TemperatureCatalog
    private let sortedCatalogKeys: [String]
    private var hid: HIDTemperatureReader?
    private var initializedHID = false

    init() {
        let name = Sysctl.string("machdep.cpu.brand_string") ?? ""
        chipName = name
        let built = TemperatureCatalog(chipName: name)
        catalog = built
        sortedCatalogKeys = built.entries.keys.sorted()
    }

    /// `inventory`: also reads every SMC sensor found and every HID service, for the checks'
    /// diagnostics. No view shows this inventory: without it, only the sensors behind the summaries
    /// are read, which shows the same values for far fewer SMC and HID calls.
    func sample(inventory: Bool = false) -> TemperatureSnapshot {
        if !initializedHID {
            initializedHID = true
            #if arch(arm64)
            hid = HIDTemperatureReader()
            #endif
        }
        // SMC inventory once per connection; only the values are read after that.
        let discovered = inventory ? smc.temperatureKeys() : []
        var snapshot = Self.readTemperatures(catalog: catalog, sortedCatalogKeys: sortedCatalogKeys,
                                             discoveredKeys: discovered,
                                             hid: { [hid] wanted in
                                                 guard let hid else { return [:] }
                                                 return inventory ? hid.sample() : hid.sample(wanted)
                                             },
                                             read: smc.temperature)
        snapshot.condition = ThermalCondition(ProcessInfo.processInfo.thermalState)
        return snapshot
    }

    static func readTemperatures(chipName: String, discoveredKeys: [String] = [],
                                 hidValues: [String: Double] = [:], read: (String) -> Double?) -> TemperatureSnapshot {
        readTemperatures(chipName: chipName, discoveredKeys: discoveredKeys, hid: { _ in hidValues }, read: read)
    }

    /// One source per aggregate: never count the same sensors twice through SMC and HID.
    /// Catalog and identification limits: Docs/Temperatures.md.
    /// `hid` gets the filter of the HID names the summaries depend on; it may return only those.
    static func readTemperatures(chipName: String, discoveredKeys: [String] = [],
                                 hid: (_ wanted: (String) -> Bool) -> [String: Double],
                                 read: (String) -> Double?) -> TemperatureSnapshot {
        let catalog = TemperatureCatalog(chipName: chipName)
        return readTemperatures(catalog: catalog, sortedCatalogKeys: catalog.entries.keys.sorted(),
                                discoveredKeys: discoveredKeys, hid: hid, read: read)
    }

    private static func readTemperatures(catalog: TemperatureCatalog, sortedCatalogKeys: [String],
                                         discoveredKeys: [String],
                                         hid: (_ wanted: (String) -> Bool) -> [String: Double],
                                         read: (String) -> Double?) -> TemperatureSnapshot {
        let keys: [String] = discoveredKeys.isEmpty
            ? sortedCatalogKeys
            : Set(discoveredKeys + sortedCatalogKeys).sorted()
        let smcSensors = keys.compactMap { key -> TemperatureReading? in
            guard key.hasPrefix("T"), let value = read(key), valid(value) else { return nil }
            let entry = catalog.entries[key]
            return TemperatureReading(key: key, name: entry?.name ?? "Sensor \(key)",
                                      group: entry?.group ?? .unknown, source: .smc, celsius: value)
        }
        let indexed = Dictionary(uniqueKeysWithValues: smcSensors.map { ($0.key, $0) })
        func values(_ keys: [String]) -> [TemperatureReading] { keys.compactMap { indexed[$0] } }
        func preferred(_ primary: [String], _ fallback: [String]) -> [TemperatureReading] {
            let readings = values(primary)
            return readings.isEmpty ? values(fallback) : readings
        }
        var performance = preferred(catalog.performance, catalog.alternatePerformance)
        var efficiency = values(catalog.efficiency)
        var superCPU = values(catalog.superCPU)
        var gpu = preferred(catalog.gpu, catalog.alternateGPU)

        // HID: battery and storage, plus the families missing from the SMC. Nothing else goes into the summaries.
        var wantedGroups: Set<TemperatureGroup> = [.battery, .storage]
        if performance.isEmpty { wantedGroups.insert(.performance) }
        if efficiency.isEmpty { wantedGroups.insert(.efficiency) }
        if superCPU.isEmpty { wantedGroups.insert(.superCPU) }
        if gpu.isEmpty { wantedGroups.insert(.gpu) }
        let hidValues = hid { wantedGroups.contains(TemperatureCatalog.hidGroup($0)) }
        let hidSensors = hidValues.keys.sorted().compactMap { key -> TemperatureReading? in
            guard let value = hidValues[key], valid(value) else { return nil }
            let group = TemperatureCatalog.hidGroup(key)
            // The system name is kept: the numbers are not core identifiers.
            return TemperatureReading(key: key, name: key, group: group, source: .hid, celsius: value)
        }
        func hidGroup(_ group: TemperatureGroup) -> [TemperatureReading] {
            hidSensors.filter { $0.group == group }
        }
        func mean(_ readings: [TemperatureReading]) -> Double? {
            readings.isEmpty ? nil : readings.reduce(0) { $0 + $1.celsius } / Double(readings.count)
        }
        // A missing SMC family can be replaced by its exact HID family.
        if performance.isEmpty { performance = hidGroup(.performance) }
        if efficiency.isEmpty { efficiency = hidGroup(.efficiency) }
        if superCPU.isEmpty { superCPU = hidGroup(.superCPU) }
        var cpu = performance + efficiency + superCPU
        if cpu.isEmpty {
            cpu = Array(values(["TCAD", "TC0D", "TC0F", "TC0E", "TC0P"]).prefix(1))
        }
        if gpu.isEmpty { gpu = hidGroup(.gpu) }
        if gpu.isEmpty { gpu = Array(values(["TG0D", "TGDD", "TCGC", "TG0P"]).prefix(1)) }
        // Battery and NAND from HID: explicit labels rather than ambiguous SMC keys.
        let battery = hidSensors.first { $0.key == "gas gauge battery" }?.celsius
            ?? values(["TB0T", "TB1T", "TB2T"]).first?.celsius
        let ssd = hidSensors.first { $0.key == "NAND CH0 temp" }?.celsius
            ?? hidGroup(.storage).first?.celsius
            ?? values(["TH0T", "TH0x", "TH0P", "TH0A", "TH0B", "TH0C"]).first?.celsius
        return TemperatureSnapshot(cpu: mean(cpu), gpu: mean(gpu), battery: battery, ssd: ssd,
                                   ambient: indexed["TAOL"]?.celsius,
                                   airflowLeft: indexed["TaLP"]?.celsius, airflowRight: indexed["TaRF"]?.celsius,
                                   wifi: indexed["TW0P"]?.celsius,
                                   performance: mean(performance), efficiency: mean(efficiency), superCPU: mean(superCPU),
                                   cpuMaximum: cpu.map(\.celsius).max(), gpuMaximum: gpu.map(\.celsius).max(),
                                   cpuSensors: cpu, gpuSensors: gpu,
                                   sensors: smcSensors + hidSensors.filter { !$0.key.lowercased().hasSuffix("tcal") },
                                   calibrations: hidSensors.filter { $0.key.lowercased().hasSuffix("tcal") })
    }

    /// Under 10 °C in a running Mac is a bogus reading (an M2 Ultra GPU at 5 °C, macmon #68), not cold.
    static func valid(_ value: Double) -> Bool { value.isFinite && value >= 10 && value <= 150 }
}

/// Roles come only from checked catalogs, never from a bare Tp/Tf prefix.
private struct TemperatureCatalog {
    struct Entry { let name: String; let group: TemperatureGroup }
    var entries: [String: Entry] = [:]
    var performance: [String] = []
    var alternatePerformance: [String] = []
    var efficiency: [String] = []
    var superCPU: [String] = []
    var gpu: [String] = []
    var alternateGPU: [String] = []

    init(chipName: String) {
        func isChip(_ name: String) -> Bool { chipName == name || chipName.hasPrefix(name + " ") }
        let m1P = ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"]
        let m2P = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"]
        let m1G = ["Tg05", "Tg0D", "Tg0L", "Tg0T"]
        if isChip("Apple M1") {
            performance = m1P; efficiency = ["Tp09", "Tp0T"]; gpu = m1G
        } else if isChip("Apple M2") {
            performance = m2P; efficiency = ["Tp1h", "Tp1t", "Tp1p", "Tp1l"]
            gpu = ["Tg0f", "Tg0j"]
        } else if isChip("Apple M3") {
            performance = ["Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"]
            efficiency = ["Te05", "Te0L", "Te0P", "Te0S"]
            gpu = ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]
            // Mac15,13 on macOS 27: an alternate catalog that is actually readable.
            alternatePerformance = m2P + ["Tp0H", "Tp0L", "Tp0P"]
            alternateGPU = m1G + ["Tg0f", "Tg0j", "Tg0P", "Tg0X", "Tg0b", "Tg0v"]
        } else if isChip("Apple M4") {
            performance = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"]
            efficiency = ["Te05", "Te0S", "Te09", "Te0H"]
            gpu = (chipName == "Apple M4" ? ["Tg0G", "Tg0H"] : ["Tg1U", "Tg1k"])
                + ["Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]
        } else if isChip("Apple M5") {
            superCPU = ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K"]
            performance = ["Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"]
            gpu = ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]
        } else if isChip("Apple M6") {
            // Three tiers at once (Stats, m6Gen): super, performance and efficiency.
            superCPU = ["Tp0j", "Tp0g", "Tp09", "Tp07"]
            performance = ["Tp0m", "Tp0L", "Tp0I", "Tp0d", "Tp0E", "Tp0G", "Tp0b", "Tp05"]
            efficiency = ["Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i"]
            gpu = ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d", "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1g", "Tg1h"]
        } else if isChip("Apple A18 Pro") {
            performance = ["Tp05", "Tp0D"]; efficiency = ["Te05", "Te0S"]
            gpu = ["Tg05", "Tg0D", "Tg0L", "Tg0e"]
        }
        add(performance + alternatePerformance, group: .performance, name: "CPU performance sensor")
        add(efficiency, group: .efficiency, name: "CPU efficiency sensor")
        add(superCPU, group: .superCPU, name: "CPU super sensor")
        add(gpu + alternateGPU, group: .gpu, name: "GPU sensor")
        for (key, name, group) in [
            ("TCAD", "CPU package", TemperatureGroup.cpu), ("TC0D", "CPU diode", .cpu),
            ("TC0F", "CPU diode filtered", .cpu), ("TC0E", "CPU diode virtual", .cpu),
            ("TC0H", "CPU heatsink", .cpu), ("TG0H", "GPU heatsink", .gpu),
            ("TC0P", "CPU proximity", .cpu), ("TG0D", "GPU diode", .gpu),
            ("TGDD", "GPU AMD", .gpu), ("TCGC", "GPU Intel", .gpu), ("TG0P", "GPU proximity", .gpu),
            ("TB0T", "Battery", .battery), ("TB1T", "Battery 1", .battery), ("TB2T", "Battery 2", .battery),
            ("TH0T", "Storage", .storage), ("TH0x", "NAND", .storage), ("TH0P", "Storage proximity", .storage),
            ("Tm0P", "Logic board", .system), ("TW0P", "Wi-Fi", .system), ("TL0P", "Display", .system),
            ("TTLD", "Thunderbolt left", .system), ("TTRD", "Thunderbolt right", .system),
            ("TaLP", "Airflow left", .system), ("TaRF", "Airflow right", .system),
            ("TAOL", "Ambient air near the lid", .system)
        ] { entries[key] = Entry(name: name, group: group) }
        for index in 0..<10 {
            entries["TA\(index)P"] = Entry(name: "Ambient \(index + 1)", group: .system)
            entries["TI\(index)P"] = Entry(name: "Thunderbolt \(index + 1)", group: .system)
            for suffix in ["A", "B", "C"] {
                entries["TH\(index)\(suffix)"] = Entry(name: "Storage \(index + 1) (\(suffix))", group: .storage)
            }
        }
        if isChip("Apple M1") {
            add(["Tm02", "Tm06", "Tm08", "Tm09"], group: .memory, name: "Memory sensor")
        } else if isChip("Apple M4") {
            add(["Tm0p", "Tm1p", "Tm2p"], group: .memory, name: "Memory proximity")
        }
    }

    private mutating func add(_ keys: [String], group: TemperatureGroup, name: String) {
        for key in keys { entries[key] = Entry(name: "\(name) · \(key)", group: group) }
    }

    static func hidGroup(_ key: String) -> TemperatureGroup {
        // Recognize only full names with a numeric suffix.
        for (prefix, group) in [
            ("pACC MTR Temp Sensor", TemperatureGroup.performance), ("eACC MTR Temp Sensor", .efficiency),
            ("GPU MTR Temp Sensor", .gpu), ("SOC MTR Temp Sensor", .soc),
            ("ANE MTR Temp Sensor", .ane), ("ISP MTR Temp Sensor", .isp),
            ("PMGR SOC Die Temp Sensor", .power), ("PMU tdev", .power), ("PMU tdie", .power)
        ] where key.hasPrefix(prefix) {
            if Int(key.dropFirst(prefix.count)) != nil { return group }
        }
        if key == "gas gauge battery" { return .battery }
        // Prefix tested first: most names never need the regular expression.
        if key.hasPrefix("PMU"), key.range(of: "^PMU[0-9]* (tdie|tdev)[0-9]+$", options: .regularExpression) != nil { return .power }
        if key.hasPrefix("NAND CH"), key.hasSuffix(" temp"),
           Int(key.dropFirst(7).dropLast(5)) != nil { return .storage }
        return .unknown
    }
}

/// Private HID symbols loaded at run time: unavailable means no HID sensors.
/// Contract and units checked against macmon/src_lib/sources.rs and Stats/Kit/bridge.
private final class HIDTemperatureReader {
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias Match = @convention(c) (AnyObject, CFDictionary) -> Void
    typealias Services = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias Property = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
    typealias Event = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias Value = @convention(c) (AnyObject, Int32) -> Double
    private struct CachedService {
        let service: AnyObject
        let name: String
    }

    private let library: UnsafeMutableRawPointer
    private var client: AnyObject?
    private var cachedServices: [CachedService]?
    private let services: Services
    private let property: Property
    private let event: Event
    private let value: Value

    init?() {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let pointer = dlsym(library, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", Create.self),
              let match = symbol("IOHIDEventSystemClientSetMatching", Match.self),
              let services = symbol("IOHIDEventSystemClientCopyServices", Services.self),
              let property = symbol("IOHIDServiceClientCopyProperty", Property.self),
              let event = symbol("IOHIDServiceClientCopyEvent", Event.self),
              let value = symbol("IOHIDEventGetFloatValue", Value.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else {
            dlclose(library); return nil
        }
        self.library = library; self.client = client
        self.services = services; self.property = property; self.event = event; self.value = value
        match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
    }

    deinit { cachedServices = nil; client = nil; dlclose(library) }

    /// `wanted`: names to read, all by default. The service list and product names are cached so
    /// steady-state readings perform only the IPC event calls for the needed sensors.
    func sample(_ wanted: (String) -> Bool = { _ in true }) -> [String: Double] {
        if cachedServices == nil { refreshServices() }
        let (readings, attempted) = readCached(wanted)
        if !readings.isEmpty || attempted == 0 { return readings }
        // Every matching cached service failed (e.g. after sleep/wake): refresh once and retry.
        refreshServices()
        return readCached(wanted).readings
    }

    private func refreshServices() {
        guard let client, let list = services(client)?.takeRetainedValue() else {
            cachedServices = nil
            return
        }
        let productKey = "Product" as CFString
        var result: [CachedService] = []
        for service in list as [AnyObject] {
            guard let name = property(service, productKey)?.takeRetainedValue() as? String else { continue }
            result.append(CachedService(service: service, name: name))
        }
        cachedServices = result
    }

    private func readCached(_ wanted: (String) -> Bool) -> (readings: [String: Double], attempted: Int) {
        guard let cachedServices else { return ([:], 0) }
        var readings: [String: Double] = [:]
        var attempted = 0
        for entry in cachedServices where wanted(entry.name) {
            attempted += 1
            guard let event = event(entry.service, 15, 0, 0)?.takeRetainedValue() else { continue }
            let celsius = value(event, 15 << 16)
            guard TemperatureSampler.valid(celsius) else { continue }
            // Same label: one value, the hottest, with no double count.
            readings[entry.name] = max(readings[entry.name] ?? celsius, celsius)
        }
        return (readings, attempted)
    }
}

/// Read-only AppleSMC protocol, through IOConnectCallStructMethod (selector 2).
/// 80-byte ABI: https://github.com/exelban/stats/blob/master/SMC/smc.swift
/// One instance per sampler: each keeps its own connection and metadata cache.
final class SMCReader {
    private var connection: io_connect_t = 0
    private var metadata: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private var unavailable: Set<UInt32> = []
    private var discoveredKeys: [String]?

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    func temperatureKeys() -> [String] {
        if let discoveredKeys { return discoveredKeys }
        guard let countValue = readValue("#KEY"), countValue.type == 0x75693332, countValue.bytes.count == 4 else { return [] }
        let count = countValue.bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard (1...16384).contains(count) else { return [] }
        var keys: [String] = []
        for index in 0..<count {
            guard let response = call(key: 0, command: 8, index: index), response[40] == 0 else {
                // Never keep an incomplete inventory after a transport error.
                return []
            }
            let key = Self.uint32(response, at: 0)
            let bytes = (0..<4).reversed().map { UInt8(truncatingIfNeeded: key >> ($0 * 8)) }
            guard bytes.first == 0x54, bytes.allSatisfy({ (32...126).contains($0) }) else { continue }
            keys.append(String(decoding: bytes, as: UTF8.self))
        }
        discoveredKeys = keys
        return keys
    }

    func temperature(_ name: String) -> Double? {
        guard let reading = readValue(name, temperatureOnly: true) else { return nil }
        return SMCTemperatureDecoder.decode(type: reading.type, bytes: reading.bytes)
    }

    /// Any numeric value (fan speeds and counts).
    func number(_ name: String) -> Double? {
        guard let reading = readValue(name) else { return nil }
        return SMCValueDecoder.decode(type: reading.type, bytes: reading.bytes)
    }

    private func readValue(_ name: String, temperatureOnly: Bool = false) -> (type: UInt32, bytes: [UInt8])? {
        guard name.utf8.count == 4, open() else { return nil }
        let key = name.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard !unavailable.contains(key) else { return nil }
        var info = metadata[key]
        if info == nil {
            guard let response = call(key: key, command: 9) else { return nil }
            if response[40] == 0x84 {
                unavailable.insert(key)
                return nil
            }
            guard response[40] == 0 else { return nil }
            let size = Self.uint32(response, at: 28)
            let type = Self.uint32(response, at: 32)
            guard (1...32).contains(size) else { return nil }
            info = (size, type)
            metadata[key] = info
        }
        guard let info else { return nil }
        if temperatureOnly && !((info.type == 0x666c7420 && info.size == 4) || (info.type == 0x73703738 && info.size == 2)) {
            return nil
        }
        guard
              let response = call(key: key, command: 5, size: info.size), response[40] == 0
        else { return nil }
        return (info.type, Array(response[48..<(48 + Int(info.size))]))
    }

    private func open() -> Bool {
        if connection != 0 { return true }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        var candidate: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &candidate) == KERN_SUCCESS else { return false }
        connection = candidate
        return true
    }

    private func call(key: UInt32, command: UInt8, size: UInt32 = 0, index: UInt32 = 0) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        for index in 0..<4 {
            input[index] = UInt8(truncatingIfNeeded: key >> (index * 8))
            input[28 + index] = UInt8(truncatingIfNeeded: size >> (index * 8))
        }
        for offset in 0..<4 { input[44 + offset] = UInt8(truncatingIfNeeded: index >> (offset * 8)) }
        input[42] = command
        var outputSize = output.count
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, source.count, destination.baseAddress, &outputSize)
            }
        }
        guard result == KERN_SUCCESS, outputSize == 80 else {
            // A connection invalidated (after sleep, for example) is opened again on the next call.
            IOServiceClose(connection)
            connection = 0
            metadata.removeAll()
            unavailable.removeAll()
            discoveredKeys = nil
            return nil
        }
        return output
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | (UInt32(bytes[offset + $1]) << ($1 * 8)) }
    }
}

enum SMCTemperatureDecoder {
    static func decode(type: UInt32, bytes: [UInt8]) -> Double? {
        switch type {
        case 0x666c7420 where bytes.count == 4: // flt: little-endian Float32 on macOS
            let bits = (0..<4).reduce(UInt32(0)) { $0 | (UInt32(bytes[$1]) << ($1 * 8)) }
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case 0x73703738 where bytes.count == 2: // sp78: signed fixed-point, big-endian
            let bits = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            return Double(Int16(bitPattern: bits)) / 256
        default: return nil
        }
    }
}

/// Numeric SMC types other than temperatures: flt (Apple silicon), fpe2 (Intel), unsigned integers.
enum SMCValueDecoder {
    static func decode(type: UInt32, bytes: [UInt8]) -> Double? {
        switch type {
        case 0x666c7420: // flt
            return SMCTemperatureDecoder.decode(type: type, bytes: bytes)
        case 0x66706532 where bytes.count == 2: // fpe2: 14.2 fixed-point, big-endian
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case 0x75693820 where bytes.count == 1: // ui8
            return Double(bytes[0])
        case 0x75693136 where bytes.count == 2: // ui16, big-endian
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default: return nil
        }
    }
}
