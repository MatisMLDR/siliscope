import Foundation
import IOKit
import Darwin

struct ClockDomainSnapshot: Sendable {
    var frequencyMHz: Double?
    var maximumMHz: Double?
    /// Share of time spent active, averaged over the group's cores (0...1).
    var activity: Double?

    var fractionOfMaximum: Double? {
        guard let frequencyMHz, let maximumMHz, maximumMHz > 0 else { return nil }
        return frequencyMHz / maximumMHz
    }
}

/// One domain per core group, in the order of `ChipInfo.clusters`: index 0 = hw.perflevel0
/// (fastest cores: performance up to M4, super from M5 on), then the next ones
/// (efficiency, or performance on M5 Pro/Max, performance then efficiency on M6).
struct FrequencySnapshot: Sendable {
    var clusters: [ClockDomainSnapshot] = []
    var gpu = ClockDomainSnapshot()
    /// Share of the GPU's working time its power controller held the clock down for heat (`PWRCTRL`). Read
    /// only on request (Mac without fans, for the Throttling tile); nil otherwise or when the channel is missing.
    var gpuThermalLimit: Double?
    var interval: TimeInterval?

    /// Empty domain until the group has been read.
    func cluster(_ index: Int) -> ClockDomainSnapshot {
        clusters.indices.contains(index) ? clusters[index] : ClockDomainSnapshot()
    }
}

/// Decoding kept apart from the private interfaces, also used by the checks.
/// Rules per chip: Docs/Chips.md.
enum FrequencyDecoder {
    struct State {
        var name: String
        var ticks: Int64
    }

    struct Residency {
        var active: Double
        var total: Double
        var weightedMHz: Double?
    }

    /// Family of a per-core IOReport channel. P = fastest cores (performance up to M4,
    /// super after that), M = performance cores next to super cores (M5 Pro/Max, M6), E = efficiency.
    enum CoreKind: Sendable, CaseIterable { case p, m, e }

    struct CPUTables: Equatable, Sendable {
        var p: [Double] = []
        var m: [Double] = []
        var e: [Double] = []

        subscript(kind: CoreKind) -> [Double] {
            switch kind {
            case .p: p
            case .m: m
            case .e: e
            }
        }
    }

    /// Per-core names, matched in full:
    /// - `PCPU3`, `ECPU0`, `MCPU13` (M1–M5; `MCPU1x` = second performance group of the M5 Pro/Max);
    /// - `DIE_1_PCPU1_CPU3`, `DIE_0_ECPU_CPU0` (Ultra: die, group, then core);
    /// - `EACC_ECPU2`, `PACC0_MCPU5` (M6, three tiers at once).
    /// Aggregates and variants (`PCPU`, `PCPU_PM`, `ECPU0_PM_IDLE`): nil, so no core counts twice.
    static func cpuChannel(_ name: String) -> CoreKind? {
        guard name.range(of: "^(DIE_[0-9]+_)?([A-Z]ACC[0-9]*_)?(PCPU|MCPU|ECPU)([0-9]+|[0-9]*_CPU[0-9]+)$",
                         options: .regularExpression) != nil else { return nil }
        // The accepted prefixes (DIE_n_, EACC_, PACC0_) contain none of the three families.
        if name.contains("PCPU") { return .p }
        return name.contains("MCPU") ? .m : .e
    }

    /// `GPUPH`, or one channel per die on Ultra chips (`DIE_1_GPUPH`).
    static func isGPUChannel(_ name: String) -> Bool {
        name == "GPUPH" || name.range(of: "^DIE_[0-9]+_GPUPH$", options: .regularExpression) != nil
    }

    /// `PWRCTRL` (subgroup "GPU Power Controller States"), or one per die (`DIE_1_PWRCTRL`).
    static func isGPUPowerControllerChannel(_ name: String) -> Bool {
        name.range(of: "^(DIE_[0-9]+_)?PWRCTRL$", options: .regularExpression) != nil
    }

    /// States in which the GPU's power controller holds the clock down for heat: a power zone set by
    /// thermal management (`PWR_ZONE`), the fast die-temperature loop (`FAST_DIE`), closed-loop thermal
    /// management (`CLTMLIMI`). The others pick the clock for work (`PERF`), frame deadlines or power.
    static let gpuThermalLimitStates: Set<String> = ["PWR_ZONE", "FAST_DIE", "CLTMLIMI"]
    /// Left out of the working time.
    static let gpuIdleControllerStates: Set<String> = ["IDLE_OFF", "STANDBY", "OFF"]

    /// Share of the GPU's working time spent in a thermal limit state. nil: not this channel's states.
    static func thermalLimitShare(_ states: [State]) -> Double? {
        guard states.allSatisfy({ $0.ticks >= 0 }),
              states.contains(where: { gpuThermalLimitStates.contains($0.name.uppercased()) }) else { return nil }
        var limited = 0.0
        var working = 0.0
        for state in states {
            let name = state.name.uppercased()
            guard !gpuIdleControllerStates.contains(name) else { continue }
            working += Double(state.ticks)
            if gpuThermalLimitStates.contains(name) { limited += Double(state.ticks) }
        }
        guard working > 0 else { return states.contains { $0.ticks > 0 } ? 0 : nil }
        return limited / working
    }

    /// hw.perflevel tier of a family, from the fastest (0) to the most efficient, like macmon's
    /// `cpu_tier_index`: P = tier 0, E = last tier, M = tier 1 when there are three tiers, otherwise the
    /// last one (M5 Pro/Max: super then performance, no efficiency cores).
    static func tier(of kind: CoreKind, tiers: Int) -> Int? {
        guard tiers > 0 else { return nil }
        switch kind {
        case .p: return 0
        case .e: return tiers - 1
        case .m: return tiers >= 3 ? 1 : tiers - 1
        }
    }

    /// Unit read from the values: Hz (M1–M3, A chips) or kHz (M4 and later). The valid ranges do not
    /// overlap (100 to 6,000 MHz = 1e8 to 6e9 Hz, or 1e5 to 6e6 kHz): no chip name needed.
    static func table(_ data: Data) -> [Double]? {
        table(data, scale: 1e6) ?? table(data, scale: 1e3)
    }

    /// pmgr property `acc-clusters`: one 8-byte block per core group, byte 0 = number of its
    /// `voltage-states` table (Mac17,9: 22 and 23 for the two performance groups, 5 for the super cores).
    static func accClusters(_ data: Data) -> [Int]? {
        guard !data.isEmpty, data.count.isMultiple(of: 8) else { return nil }
        return stride(from: 0, to: data.count, by: 8).map { Int(data[data.startIndex + $0]) }
    }

    /// Tables of the core groups: duplicates removed (two groups, one table), then sorted by
    /// maximum frequency. P = the fastest, E = the slowest, M = the second when there are three,
    /// otherwise the slowest. A single table serves only the P cores: nothing is assigned by guesswork.
    static func cpuTables(_ tables: [[Double]]) -> CPUTables {
        var distinct: [[Double]] = []
        for table in tables where !table.isEmpty && !distinct.contains(table) { distinct.append(table) }
        distinct.sort { ($0.max() ?? 0) > ($1.max() ?? 0) }
        guard let fastest = distinct.first else { return CPUTables() }
        guard let slowest = distinct.last, distinct.count > 1 else { return CPUTables(p: fastest) }
        return CPUTables(p: fastest, m: distinct.count >= 3 ? distinct[1] : slowest, e: slowest)
    }

    static func table(_ data: Data, scale: Double) -> [Double]? {
        guard !data.isEmpty, data.count.isMultiple(of: 8), scale > 0 else { return nil }
        let values = stride(from: 0, to: data.count, by: 8).map { offset in
            Double(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.littleEndian) / scale
        }
        // Keep the order and the zeros: the state indexes point into it.
        guard values.allSatisfy({ $0.isFinite && (0...6000).contains($0) }),
              values.contains(where: { $0 > 100 }) else { return nil }
        return values
    }

    static func residency(_ states: [State], table: [Double]) -> Residency? {
        guard !states.isEmpty, states.allSatisfy({ $0.ticks >= 0 }) else { return nil }
        var active = 0.0
        var total = 0.0
        var weighted = 0.0
        var frequencyKnown = true
        for state in states {
            let ticks = Double(state.ticks)
            total += ticks
            if isIdleStateName(state.name) { continue }
            guard ticks > 0 else { continue }
            active += ticks
            // A future label can be active or not: never invent its activity.
            guard let index = parseStateIndex(state.name) else { return nil }
            // A known P/V state without a decodable frequency is still an active state.
            guard table.indices.contains(index), table[index] > 0 else {
                frequencyKnown = false
                continue
            }
            weighted += table[index] * ticks
        }
        guard total > 0 else { return nil }
        return Residency(active: active, total: total, weightedMHz: frequencyKnown ? weighted : nil)
    }

    /// Zero-allocation ASCII case-insensitive check for `"IDLE"`, `"OFF"`, `"DOWN"`.
    private static func isIdleStateName(_ name: String) -> Bool {
        func equalsASCII(_ target: StaticString) -> Bool {
            let utf8 = name.utf8
            guard utf8.count == target.utf8CodeUnitCount else { return false }
            return target.withUTF8Buffer { expected in
                var i = utf8.startIndex
                for byte in expected {
                    var c = utf8[i]
                    if c >= 97 && c <= 122 { c -= 32 }
                    if c != byte { return false }
                    i = utf8.index(after: i)
                }
                return true
            }
        }
        return equalsASCII("IDLE") || equalsASCII("OFF") || equalsASCII("DOWN")
    }

    /// Zero-allocation parser for `"P<n>"` and `"V<n>P<m>"` (case-insensitive ASCII).
    private static func parseStateIndex(_ name: String) -> Int? {
        let utf8 = name.utf8
        guard let first = utf8.first else { return nil }
        let upperFirst = (first >= 97 && first <= 122) ? first - 32 : first
        if upperFirst == 80 { // 'P'
            return parseDigits(utf8.dropFirst())
        }
        if upperFirst == 86 { // 'V'
            let rest = utf8.dropFirst()
            guard let sep = rest.firstIndex(where: { $0 == 80 || $0 == 112 }) else { return nil } // 'P' or 'p'
            guard parseDigits(rest[rest.index(after: sep)...]) != nil else { return nil }
            return parseDigits(rest[..<sep])
        }
        return nil
    }

    private static func parseDigits(_ bytes: Substring.UTF8View) -> Int? {
        guard !bytes.isEmpty else { return nil }
        var value = 0
        for byte in bytes {
            guard byte >= 48 && byte <= 57 else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        return value
    }

    static func domain(_ readings: [Residency], expectedCount: Int, table: [Double]) -> ClockDomainSnapshot {
        let maximum = table.filter { $0 > 0 }.max()
        guard expectedCount > 0, readings.count == expectedCount else {
            return ClockDomainSnapshot(maximumMHz: maximum)
        }
        let total = readings.reduce(0) { $0 + $1.total }
        let active = readings.reduce(0) { $0 + $1.active }
        let weighted = readings.compactMap(\.weightedMHz)
        let frequency = active > 0 && weighted.count == readings.count ? weighted.reduce(0, +) / active : nil
        return ClockDomainSnapshot(frequencyMHz: frequency, maximumMHz: maximum, activity: active / total)
    }
}

/// In-process IOReport reading, owned by the Sampler actor only.
/// Method sources: macmon (src_lib/metrics.rs, sources.rs), py-actop (native_sys.py).
/// No admin helper and no powermetrics. If the channels change, the data is unavailable.
final class FrequencySampler {
    private var reader: FrequencyReader?
    private var initialized = false
    private let gpuThermalLimit: Bool

    /// `gpuThermalLimit`: also read why the GPU's power controller picks its clock (Mac without fans).
    init(gpuThermalLimit: Bool = false) {
        self.gpuThermalLimit = gpuThermalLimit
    }

    func prime() {
        initializeIfNeeded()
        reader?.prime()
    }

    func sample() -> FrequencySnapshot {
        initializeIfNeeded()
        return reader?.sample() ?? FrequencySnapshot()
    }

    private func initializeIfNeeded() {
        guard !initialized else { return }
        initialized = true
        // The actor starts the reader: no IOReport access while the model initializes on the main thread.
        reader = FrequencyReader(gpuThermalLimit: gpuThermalLimit)
    }
}

private final class IOReportAPI {
    typealias Copy = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    typealias Merge = @convention(c) (CFMutableDictionary?, CFMutableDictionary?, CFTypeRef?) -> Void
    typealias Subscribe = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary?, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> Unmanaged<AnyObject>?
    typealias Sample = @convention(c) (AnyObject?, CFMutableDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Delta = @convention(c) (CFDictionary?, CFDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias Iterate = @convention(c) (CFDictionary?, @convention(block) (CFDictionary) -> Int32) -> Int32
    typealias Name = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias Count = @convention(c) (CFDictionary) -> Int32
    typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias Residency = @convention(c) (CFDictionary, Int32) -> Int64

    let copy: Copy
    let merge: Merge
    let subscribe: Subscribe
    let sample: Sample
    let delta: Delta
    let iterate: Iterate
    let name: Name
    let count: Count
    let stateName: StateName
    let residency: Residency
    private let library: UnsafeMutableRawPointer

    init?() {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let pointer = dlsym(library, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let copy = symbol("IOReportCopyChannelsInGroup", Copy.self),
              let merge = symbol("IOReportMergeChannels", Merge.self),
              let subscribe = symbol("IOReportCreateSubscription", Subscribe.self),
              let sample = symbol("IOReportCreateSamples", Sample.self),
              let delta = symbol("IOReportCreateSamplesDelta", Delta.self),
              let iterate = symbol("IOReportIterate", Iterate.self),
              let name = symbol("IOReportChannelGetChannelName", Name.self),
              let count = symbol("IOReportStateGetCount", Count.self),
              let stateName = symbol("IOReportStateGetNameForIndex", StateName.self),
              let residency = symbol("IOReportStateGetResidency", Residency.self) else {
            dlclose(library)
            return nil
        }
        self.library = library
        self.copy = copy; self.merge = merge; self.subscribe = subscribe
        self.sample = sample; self.delta = delta; self.iterate = iterate
        self.name = name; self.count = count; self.stateName = stateName; self.residency = residency
    }

    deinit { dlclose(library) }
}

private final class FrequencyReader {
    private enum Channel {
        case cpu(FrequencyDecoder.CoreKind)
        case gpu
        case gpuPowerController
        case other
    }

    private let api: IOReportAPI
    private var subscription: AnyObject?
    private var channels: CFMutableDictionary?
    private var previous: CFDictionary?
    private var previousTime: ContinuousClock.Instant?
    private let tables: FrequencyDecoder.CPUTables
    private let gpuTable: [Double]
    /// Expected cores per hw.perflevel tier, from the fastest to the most efficient.
    private let tierCores: [Int]
    /// Table of each tier, for its maximum: the one of the family actually exposed for that tier.
    private let tierTables: [[Double]]
    /// Channel names never change: sorted once.
    private var channelKinds: [String: Channel] = [:]

    init?(gpuThermalLimit: Bool) {
        guard let api = IOReportAPI() else { return nil }
        self.api = api
        let found = Self.tables()
        let cpuTables = found.cpu
        tables = cpuTables; gpuTable = found.gpu
        let tierCores = ChipInfo.current.clusters.map(\.cores)
        self.tierCores = tierCores
        var merged: CFMutableDictionary?
        var groups = [("CPU Stats", "CPU Core Performance States"), ("GPU Stats", "GPU Performance States")]
        if gpuThermalLimit { groups.append(("GPU Stats", "GPU Power Controller States")) }
        for (group, subgroup) in groups {
            guard let next = api.copy(group as CFString, subgroup as CFString, 0, 0, 0)?.takeRetainedValue() else { continue }
            if let merged { api.merge(merged, next, nil) } else { merged = next }
        }
        guard let merged else { return nil }
        var selected: Unmanaged<CFMutableDictionary>?
        guard let subscription = api.subscribe(nil, merged, &selected, 0, nil)?.takeRetainedValue() else { return nil }
        self.subscription = subscription
        let channels = selected?.takeRetainedValue() ?? merged
        self.channels = channels
        // Families this chip exposes, read once: at tier 1, the M5 Pro/Max exposes MCPU,
        // M1–M4 and the base M5 expose ECPU. Before any reading, all are accepted, ECPU first.
        var kinds = Set<FrequencyDecoder.CoreKind>()
        if let sample = api.sample(subscription, channels, nil)?.takeRetainedValue() {
            _ = api.iterate(sample) { channel in
                if let name = api.name(channel)?.takeUnretainedValue() as String?,
                   let kind = FrequencyDecoder.cpuChannel(name) { kinds.insert(kind) }
                return 0
            }
        }
        let tiers = tierCores.count
        tierTables = (0..<tiers).map { tier in
            [FrequencyDecoder.CoreKind.p, .e, .m]
                .filter { FrequencyDecoder.tier(of: $0, tiers: tiers) == tier && (kinds.isEmpty || kinds.contains($0)) }
                .map { cpuTables[$0] }
                .first { !$0.isEmpty } ?? []
        }
    }

    deinit {
        // Release the framework's objects before closing its dynamic handle.
        previous = nil; channels = nil; subscription = nil
    }

    func prime() {
        previous = api.sample(subscription, channels, nil)?.takeRetainedValue()
        previousTime = previous == nil ? nil : .now
    }

    func sample() -> FrequencySnapshot {
        var result = FrequencySnapshot(
            clusters: tierTables.map { ClockDomainSnapshot(maximumMHz: Self.maximum($0)) },
            gpu: ClockDomainSnapshot(maximumMHz: Self.maximum(gpuTable))
        )
        let now = ContinuousClock.now
        guard let current = api.sample(subscription, channels, nil)?.takeRetainedValue() else {
            previous = nil; previousTime = nil
            return result
        }
        defer { previous = current; previousTime = now }
        guard let previous, let previousTime else { return result }
        let duration = previousTime.duration(to: now).components
        let interval = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        guard interval > 0, interval <= 30,
              let delta = api.delta(previous, current, nil)?.takeRetainedValue() else { return result }
        let tiers = tierCores.count
        var cpu = Array(repeating: [FrequencyDecoder.Residency](), count: tiers)
        var gpu: [FrequencyDecoder.Residency] = []
        var thermalLimits: [Double] = []
        _ = api.iterate(delta) { [self] channel in
            let name = api.name(channel)?.takeUnretainedValue() as String? ?? ""
            let table: [Double]
            var tier: Int?
            var powerController = false
            // Exact per-core names: never mix in aggregates, PM and PM_IDLE.
            switch kind(of: name) {
            case .cpu(let kind):
                guard let index = FrequencyDecoder.tier(of: kind, tiers: tiers) else { return 0 }
                table = tables[kind]; tier = index
            case .gpu:
                table = gpuTable
            case .gpuPowerController:
                table = []; powerController = true
            case .other:
                return 0
            }
            let count = api.count(channel)
            guard count > 0, count <= 128 else { return 0 }
            let states = (0..<count).map { index in
                FrequencyDecoder.State(name: api.stateName(channel, index)?.takeUnretainedValue() as String? ?? "", ticks: api.residency(channel, index))
            }
            if powerController {
                if let share = FrequencyDecoder.thermalLimitShare(states) { thermalLimits.append(share) }
                return 0
            }
            guard let reading = FrequencyDecoder.residency(states, table: table) else { return 0 }
            if let tier { cpu[tier].append(reading) } else { gpu.append(reading) }
            return 0
        }
        // A group counts only when each of its cores was read.
        result.clusters = (0..<tiers).map { FrequencyDecoder.domain(cpu[$0], expectedCount: tierCores[$0], table: tierTables[$0]) }
        // Ultra: one GPU channel per die, averaged together.
        result.gpu = FrequencyDecoder.domain(gpu, expectedCount: max(gpu.count, 1), table: gpuTable)
        // Ultra: the most limited die.
        result.gpuThermalLimit = thermalLimits.max()
        result.interval = interval
        return result
    }

    private func kind(of name: String) -> Channel {
        if let known = channelKinds[name] { return known }
        let kind: Channel = FrequencyDecoder.cpuChannel(name).map { .cpu($0) }
            ?? (FrequencyDecoder.isGPUChannel(name) ? .gpu
                : FrequencyDecoder.isGPUPowerControllerChannel(name) ? .gpuPowerController : .other)
        channelKinds[name] = kind
        return kind
    }

    private static func maximum(_ table: [Double]) -> Double? { table.filter { $0 > 0 }.max() }

    /// DVFS tables of the `pmgr` node (`pmgr-child` from M6 on, according to macmon). First `acc-clusters`,
    /// the list of core group tables the chip gives itself. Otherwise the known keys:
    /// voltage-states1 = ECPU, 5 = PCPU, 22/23 = MCPU (M5 Pro/Max; identical on Mac17,9), 9 = GPU.
    private static func tables() -> (cpu: FrequencyDecoder.CPUTables, gpu: [Double]) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &iterator) == KERN_SUCCESS
        else { return (.init(), []) }
        defer { IOObjectRelease(iterator) }
        var cpu = FrequencyDecoder.CPUTables()
        var gpu: [Double] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(service, &name)
            let serviceName = String(decoding: name.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard serviceName == "pmgr" || serviceName == "pmgr-child" else { continue }
            func data(_ key: String) -> Data? {
                IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? Data
            }
            /// CPU frequencies: the `-sram` variant first; the plain variant does not hold frequencies everywhere.
            func table(_ indices: [Int], sramFirst: Bool = true) -> [Double] {
                for index in indices {
                    let keys = ["voltage-states\(index)-sram", "voltage-states\(index)"]
                    for key in sramFirst ? keys : keys.reversed() {
                        if let data = data(key), let values = FrequencyDecoder.table(data) { return values }
                    }
                }
                return []
            }
            var found = data("acc-clusters").flatMap(FrequencyDecoder.accClusters)
                .map { FrequencyDecoder.cpuTables($0.map { table([$0]) }) } ?? .init()
            if found.p.isEmpty { found.p = table([5]) }
            if found.m.isEmpty { found.m = table([22, 23]) }
            if found.e.isEmpty { found.e = table([1]) }
            // Ultra or M6: several possible nodes; the first one that gives a table wins.
            if cpu.p.isEmpty { cpu.p = found.p }
            if cpu.m.isEmpty { cpu.m = found.m }
            if cpu.e.isEmpty { cpu.e = found.e }
            if gpu.isEmpty { gpu = table([9], sramFirst: false) }
        }
        return (cpu, gpu)
    }
}
