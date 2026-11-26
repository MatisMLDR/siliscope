import Foundation

@main
struct FrequencyChecks {
    static func main() async throws {
        let table = [800.0, 1600, 3200]
        let cpu = FrequencyDecoder.residency([
            .init(name: "IDLE", ticks: 60), .init(name: "V0P2", ticks: 10),
            .init(name: "V2P0", ticks: 30)
        ], table: table)!
        let domain = FrequencyDecoder.domain([cpu], expectedCount: 1, table: table)
        precondition(abs(domain.frequencyMHz! - 2600) < 0.01, "Average over the active time, not diluted by idle time")
        precondition(domain.activity == 0.4 && domain.fractionOfMaximum == 0.8125)
        let sleeping = FrequencyDecoder.residency([.init(name: "OFF", ticks: 100)], table: table)!
        let sleepingDomain = FrequencyDecoder.domain([sleeping], expectedCount: 1, table: table)
        precondition(sleepingDomain.frequencyMHz == nil && sleepingDomain.activity == 0, "Idle is not a low measured frequency")
        let gpu = FrequencyDecoder.residency([.init(name: "OFF", ticks: 80), .init(name: "P1", ticks: 20)], table: [0, 338, 618])!
        precondition(gpu.weightedMHz == 6760 && gpu.active == 20, "GPU index P1 after the zero, not after sorting the table")
        let unknown = FrequencyDecoder.residency([.init(name: "P15", ticks: 20), .init(name: "OFF", ticks: 80)], table: [0, 338])!
        precondition(unknown.weightedMHz == nil && unknown.active == 20, "An unknown active state does not become idle")
        precondition(FrequencyDecoder.residency([.init(name: "V1Pfuture", ticks: 10)], table: table)?.weightedMHz == nil)
        precondition(FrequencyDecoder.residency([.init(name: "FUTURE", ticks: 10)], table: table) == nil, "An unknown label does not prove activity")
        let unvisited = FrequencyDecoder.residency([.init(name: "P15", ticks: 0), .init(name: "P1", ticks: 20)], table: [0, 338])!
        precondition(unvisited.weightedMHz == 6760, "An unknown state never visited does not void the measurement")
        precondition(FrequencyDecoder.residency([.init(name: "P1", ticks: -1)], table: table) == nil)
        precondition(FrequencyDecoder.residency([.init(name: "IDLE", ticks: 0)], table: table) == nil)
        precondition(FrequencyDecoder.domain([cpu], expectedCount: 4, table: table).activity == nil, "No aggregate over an incomplete group")
        var data = Data()
        for hz: UInt32 in [0, 338_000_000, 618_000_000] {
            var frequency = hz.littleEndian; var voltage = UInt32(900).littleEndian
            withUnsafeBytes(of: &frequency) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &voltage) { data.append(contentsOf: $0) }
        }
        precondition(FrequencyDecoder.table(data, scale: 1e6) == [0, 338, 618])
        precondition(FrequencyDecoder.table(data.dropLast(), scale: 1e6) == nil)
        precondition(FrequencyDecoder.table(data, scale: 1e3) == nil, "Incompatible units rejected")
        print("OK: decoding, weighting, idle, GPU, unknown states, incomplete group.")
        checkChips(hertz: data)
        let sampler = FrequencySampler()
        sampler.prime()
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(400))
            let reading = sampler.sample()
            let chip = ChipInfo.current
            precondition(reading.clusters.count == chip.clusters.count, "One domain per hw.perflevel tier")
            let domains = chip.clusters.indices.map { ("\(chip.clusters[$0].title) (\(chip.clusters[$0].cores) cores)", reading.cluster($0)) }
            for (name, value) in domains + [("GPU", reading.gpu)] {
                if let activity = value.activity { precondition((0...1).contains(activity)) }
                if let frequency = value.frequencyMHz {
                    precondition(frequency > 0 && frequency <= value.maximumMHz!)
                }
                if CommandLine.arguments.contains("--require-clocks") {
                    precondition(value.activity != nil && value.maximumMHz != nil, "Counters expected on this chip")
                    if (value.activity ?? 0) > 0 { precondition(value.frequencyMHz != nil, "Every active state must be decoded") }
                }
                print("\(name): \(value.frequencyMHz ?? -1) MHz, max \(value.maximumMHz ?? -1), activity \(value.activity ?? -1)")
            }
        }
        sampler.prime()
        let immediate = sampler.sample()
        precondition((immediate.interval ?? 0) < 0.1, "Priming again leaves out the period without readings")
        print("OK: repeated real reading and priming again.")
    }

    /// Rules of every chip, without the hardware: channel names, tiers, units and tables.
    static func checkChips(hertz: Data) {
        typealias Kind = FrequencyDecoder.CoreKind
        let accepted: [(String, Kind)] = [
            ("PCPU0", .p), ("ECPU3", .e), ("PCPU13", .p),            // M1–M4, Pro/Max
            ("MCPU05", .m), ("MCPU13", .m),                         // M5 Pro/Max, two performance groups
            ("DIE_1_PCPU1_CPU3", .p), ("DIE_0_ECPU_CPU0", .e),      // Ultra
            ("DIE_0_ECPU0_CPU1", .e),
            ("EACC_ECPU2", .e), ("PACC0_MCPU5", .m), ("PACC0_PCPU1", .p) // M6
        ]
        for (name, kind) in accepted {
            precondition(FrequencyDecoder.cpuChannel(name) == kind, "Per-core channel recognized: \(name)")
        }
        for name in ["PCPU", "ECPU", "PCPU_PM", "ECPU0_PM_IDLE", "PCPU0_PM", "CPU0", "GPUPH", "DIE_PCPU0",
                     "DIE_0_PCPU", "XPCPU0", "PCPU0x", "DIE_0_PCPU0_CPU", "ANE0"] {
            precondition(FrequencyDecoder.cpuChannel(name) == nil, "Aggregate or variant rejected: \(name)")
        }
        precondition(FrequencyDecoder.isGPUChannel("GPUPH") && FrequencyDecoder.isGPUChannel("DIE_1_GPUPH"))
        precondition(!FrequencyDecoder.isGPUChannel("GPUPH_PM") && !FrequencyDecoder.isGPUChannel("GPU0"))

        // hw.perflevel tiers: M1–M4 (P/E), base M5 (super/E), M5 Pro/Max (super/M), M6 (super/M/E).
        func tiers(_ count: Int) -> [Int?] { [Kind.p, .m, .e].map { FrequencyDecoder.tier(of: $0, tiers: count) } }
        precondition(tiers(2) == [0, 1, 1], "Two tiers: M or E second")
        precondition(tiers(3) == [0, 1, 2], "Three tiers: super, performance, efficiency")
        precondition(tiers(1) == [0, 0, 0] && tiers(0) == [nil, nil, nil])

        // Units: Hz up to M3 and on A chips, kHz from M4 on, without a chip name.
        precondition(FrequencyDecoder.table(hertz) == [0, 338, 618])
        var kilohertz = Data()
        for khz: UInt32 in [1_308_000, 3_000_000, 4_608_000] {
            var frequency = khz.littleEndian; var voltage = UInt32(900).littleEndian
            withUnsafeBytes(of: &frequency) { kilohertz.append(contentsOf: $0) }
            withUnsafeBytes(of: &voltage) { kilohertz.append(contentsOf: $0) }
        }
        precondition(FrequencyDecoder.table(kilohertz) == [1308, 3000, 4608])
        // Non -sram variant on Mac17,9: neither plausible Hz nor plausible kHz.
        var periods = Data()
        for value: UInt32 in [50_103, 40_454, 14_222] {
            var raw = value.littleEndian
            withUnsafeBytes(of: &raw) { periods.append(contentsOf: $0) }
            withUnsafeBytes(of: &raw) { periods.append(contentsOf: $0) }
        }
        precondition(FrequencyDecoder.table(periods) == nil, "Table without frequencies rejected")

        // acc-clusters read on Mac17,9 (M5 Pro).
        let acc = Data([22, 0, 0, 0, 0, 0, 0, 0, 23, 1, 0, 0, 0, 0, 0, 0, 5, 2, 0, 0, 0, 0, 0, 0])
        precondition(FrequencyDecoder.accClusters(acc) == [22, 23, 5])
        precondition(FrequencyDecoder.accClusters(acc.dropLast()) == nil && FrequencyDecoder.accClusters(Data()) == nil)
        precondition(FrequencyDecoder.accClusters(acc.dropFirst(8)) == [23, 5], "Sliced data read from its start")

        let superTable = [1308.0, 3000, 4608], performance = [1344.0, 2800, 4380], efficiency = [600.0, 1500, 2900]
        // M5 Pro: two performance groups with the same table, no efficiency group.
        let m5Pro = FrequencyDecoder.cpuTables([performance, performance, superTable])
        precondition(m5Pro.p == superTable && m5Pro.m == performance && m5Pro.e == performance)
        // M6: three distinct tables, out of order.
        let m6 = FrequencyDecoder.cpuTables([efficiency, superTable, performance])
        precondition(m6.p == superTable && m6.m == performance && m6.e == efficiency)
        // M1–M4: performance and efficiency.
        let classic = FrequencyDecoder.cpuTables([efficiency, superTable])
        precondition(classic.p == superTable && classic.e == efficiency)
        precondition(FrequencyDecoder.cpuTables([superTable, []]) == .init(p: superTable), "Single table: P cores only")
        precondition(FrequencyDecoder.cpuTables([]) == .init())

        // Ultra: one GPU channel per die, averaged; a missing die does not stop the other's measurement.
        let gpuTable = [0.0, 400, 1000]
        let die0 = FrequencyDecoder.residency([.init(name: "OFF", ticks: 50), .init(name: "P2", ticks: 50)], table: gpuTable)!
        let die1 = FrequencyDecoder.residency([.init(name: "OFF", ticks: 50), .init(name: "P1", ticks: 50)], table: gpuTable)!
        let ultra = FrequencyDecoder.domain([die0, die1], expectedCount: 2, table: gpuTable)
        precondition(ultra.frequencyMHz == 700 && ultra.activity == 0.5 && ultra.maximumMHz == 1000)
        let snapshot = FrequencySnapshot(clusters: [ultra])
        precondition(snapshot.cluster(0).frequencyMHz == 700 && snapshot.cluster(2).activity == nil, "Missing tier: empty domain")
        print("OK: M1–M6/Ultra channels, tiers, Hz/kHz units, acc-clusters, tables and multi-die GPU.")
    }
}
