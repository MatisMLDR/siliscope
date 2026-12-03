import Foundation

@main
struct ThrottlingChecks {
    static func main() async throws {
        checkLevels()
        checkPowerController()
        checkFullLoadClock()
        checkReduction()
        checkDetector()
        checkPowerSharing()
        checkTracker()
        try checkRealStress()
        try await checkLiveReading()
    }

    /// One verdict per macOS level; Moderate is never called throttling, an unreadable level never "None".
    static func checkLevels() {
        let expected: [(ThermalPressure, ThrottlingLevel)] = [
            (.nominal, .nominal), (.moderate, .possible), (.heavy, .active), (.trapping, .severe), (.sleeping, .critical)
        ]
        for (pressure, level) in expected {
            precondition(ThrottlingSnapshot(pressure: pressure).level == level, "\(pressure.name) → \(level)")
        }
        precondition(ThrottlingSnapshot(pressure: .moderate).level?.isThrottling == false, "Moderate pressure is not throttling")
        precondition(ThrottlingSnapshot(pressure: .heavy).level?.isThrottling == true)
        precondition(ThrottlingSnapshot().level == nil, "An unreadable pressure is not Nominal")
        precondition(ThermalPressure(rawValue: 5) == nil && ThermalPressure(rawValue: .max) == nil, "Future levels unknown")
        // Low Power Mode lowers the clocks without heat: it never changes the verdict.
        precondition(ThrottlingSnapshot(pressure: .nominal, lowPowerModeEnabled: true).level == .nominal)
        precondition(ThrottlingSnapshot(pressure: .heavy, lowPowerModeEnabled: true).level == .active)
        // A confirmed measured slowdown is throttling whatever the pressure; the pressure stays when higher.
        var measured = ThrottlingSnapshot(pressure: .nominal)
        measured.cpu.slowed = true
        precondition(measured.level == .active)
        measured.pressure = .trapping
        precondition(measured.level == .severe)
        measured.pressure = nil
        precondition(measured.level == .active, "A measured slowdown stands without the pressure")
        print("OK: Nominal → None, Moderate → Possible (not throttling), Heavy and above or a measured slowdown → throttling, unreadable → no verdict.")
    }

    /// The GPU power controller's reason: only the thermal states count, idle time is left out.
    static func checkPowerController() {
        typealias State = FrequencyDecoder.State
        let states = ["IDLE_OFF", "PERF", "POWER", "PWR_ZONE", "FAST_DIE", "UT", "PRFLIMIT", "PPMLIMIT", "CLTMLIMI",
                      "PPMTARGE", "DEADLINE", "DEADAWAR", "PRFBOOST", "PMULOOP", "STANDBY"]
        func share(_ ticks: [String: Int64]) -> Double? {
            FrequencyDecoder.thermalLimitShare(states.map { State(name: $0, ticks: ticks[$0] ?? 0) })
        }
        precondition(share(["IDLE_OFF": 500, "PERF": 50, "PWR_ZONE": 25, "FAST_DIE": 20, "CLTMLIMI": 5]) == 0.5,
                     "Idle left out, three thermal states")
        precondition(share(["PERF": 40, "DEADLINE": 40, "PPMLIMIT": 20]) == 0, "Frame pacing and power limits are not heat")
        precondition(share(["IDLE_OFF": 100]) == 0, "GPU idle the whole time: no limit")
        precondition(share([:]) == nil, "Nothing counted: no reading")
        precondition(FrequencyDecoder.thermalLimitShare([State(name: "P1", ticks: 10)]) == nil, "Not the controller's channel")
        precondition(FrequencyDecoder.thermalLimitShare([State(name: "FAST_DIE", ticks: -1)]) == nil)
        precondition(FrequencyDecoder.isGPUPowerControllerChannel("PWRCTRL") && FrequencyDecoder.isGPUPowerControllerChannel("DIE_1_PWRCTRL"))
        precondition(!FrequencyDecoder.isGPUPowerControllerChannel("AFRCTRL") && !FrequencyDecoder.isGPUPowerControllerChannel("GPUPH"))
        print("OK: GPU power controller, thermal states only (PWR_ZONE, FAST_DIE, CLTMLIMI), idle left out.")
    }

    /// Learned at full load, at Nominal, without Low Power Mode; saved per key; never above the table.
    static func checkFullLoadClock() {
        let suite = "ThrottlingChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = FullLoadClock(defaults: defaults, key: "fullLoadClockMHz.Mac15,12")
        precondition(clock.megahertz == nil)
        clock.learn(clockMHz: 3500, activity: 0.5, maximumMHz: 4056, pressure: .nominal, lowPowerMode: false)
        precondition(clock.megahertz == nil, "Half busy: single-core boost, not the all-core clock")
        clock.learn(clockMHz: 3500, activity: 1, maximumMHz: 4056, pressure: .moderate, lowPowerMode: false)
        clock.learn(clockMHz: 3500, activity: 1, maximumMHz: 4056, pressure: nil, lowPowerMode: false)
        precondition(clock.megahertz == nil, "Never learned under heat or without the pressure")
        clock.learn(clockMHz: 2600, activity: 1, maximumMHz: 4056, pressure: .nominal, lowPowerMode: true)
        precondition(clock.megahertz == nil, "Never learned in Low Power Mode")
        clock.learn(clockMHz: 5000, activity: 1, maximumMHz: 4056, pressure: .nominal, lowPowerMode: false)
        precondition(clock.megahertz == nil, "Above the declared table: bad data")
        clock.learn(clockMHz: 3680, activity: 0.97, maximumMHz: 4056, pressure: .nominal, lowPowerMode: false)
        clock.learn(clockMHz: 3600, activity: 1, maximumMHz: 4056, pressure: .nominal, lowPowerMode: false)
        precondition(clock.megahertz == 3680, "The highest all-core clock")
        precondition(FullLoadClock(defaults: defaults, key: "fullLoadClockMHz.Mac15,12").megahertz == 3680, "Saved")
        precondition(FullLoadClock(defaults: defaults, key: "fullLoadClockMHz.Mac16,12").megahertz == nil, "Per model")
        precondition(FullLoadClock(defaults: defaults, key: "fullLoadGPUClockMHz.Mac15,12").megahertz == nil, "Per domain")
        print("OK: full-load clock learned only at full load, Nominal, without Low Power Mode, saved per model and domain.")
    }

    /// The reduction exists only for a busy domain with a reference; it is shown only with heat and
    /// without Low Power Mode.
    static func checkReduction() {
        let busy = DomainEvidence(clockMHz: 2944, activity: 1, fullLoadMHz: 3680)
        precondition(abs((busy.reduction ?? 0) - 0.2) < 1e-9, "2944 of 3680 MHz: 20% below")
        precondition(DomainEvidence(clockMHz: 2944, activity: 0.5, fullLoadMHz: 3680).reduction == nil, "Light load: DVFS")
        precondition(DomainEvidence(clockMHz: 2944, activity: 1).reduction == nil, "No reference: no figure")
        precondition(DomainEvidence(clockMHz: 3800, activity: 1, fullLoadMHz: 3680).reduction == 0, "Never negative")
        func shown(_ pressure: ThermalPressure, lowPower: Bool = false) -> Double? {
            let snapshot = ThrottlingSnapshot(pressure: pressure, cpu: busy, lowPowerModeEnabled: lowPower)
            return snapshot.shownReduction(snapshot.cpu)
        }
        precondition(shown(.heavy) != nil && shown(.moderate) != nil)
        precondition(shown(.nominal) == nil, "No heat, nothing measured: no figure")
        precondition(shown(.heavy, lowPower: true) == nil, "Low Power Mode lowers the clocks itself")
        print("OK: reduction only for a busy domain with a learned reference, shown only with heat and without Low Power Mode.")
    }

    /// Two readings to enter, two to leave; heat, load and a reason required; Low Power Mode never counts.
    static func checkDetector() {
        func reading(_ reduction: Double, _ temperature: Double? = 92, activity: Double = 1) -> DomainEvidence {
            DomainEvidence(clockMHz: 4000 * (1 - reduction), activity: activity, fullLoadMHz: 4000, temperature: temperature)
        }
        var detector = SlowdownDetector()
        precondition(!detector.update(reading(0.3, 70), lowPowerMode: false) && !detector.update(reading(0.3, 70), lowPowerMode: false),
                     "Cool: a low clock is not heat")
        precondition(!detector.update(reading(0.3, nil), lowPowerMode: false) && !detector.update(reading(0.3, nil), lowPowerMode: false),
                     "No temperature: never confirmed")
        precondition(!detector.update(reading(0.12), lowPowerMode: false), "One reading is not enough")
        precondition(!detector.update(reading(0.08), lowPowerMode: false), "A reading under 10% starts over")
        precondition(!detector.update(reading(0.12), lowPowerMode: false))
        precondition(detector.update(reading(0.12), lowPowerMode: false), "Two readings in a row")
        precondition(detector.update(reading(0.07), lowPowerMode: false), "Between 5 and 10%: still slowed")
        precondition(detector.update(reading(0.02), lowPowerMode: false), "One reading under 5% is not enough to leave")
        precondition(detector.update(reading(0.12), lowPowerMode: false))
        precondition(detector.update(reading(0.02), lowPowerMode: false))
        precondition(!detector.update(reading(0.02), lowPowerMode: false), "Two readings under 5%: over")

        var load = SlowdownDetector()
        _ = load.update(reading(0.2), lowPowerMode: false)
        precondition(load.update(reading(0.2), lowPowerMode: false))
        precondition(load.update(reading(0.2, activity: 0.5), lowPowerMode: false), "One light reading keeps the state")
        precondition(!load.update(reading(0.2, activity: 0.5), lowPowerMode: false), "Two light readings: no claim left")

        var cooling = SlowdownDetector()
        _ = cooling.update(reading(0.2), lowPowerMode: false)
        _ = cooling.update(reading(0.2), lowPowerMode: false)
        precondition(!cooling.update(reading(0.2, 74), lowPowerMode: false), "Under 75 °C: over at once")

        var lowPower = SlowdownDetector()
        _ = lowPower.update(reading(0.2), lowPowerMode: false)
        _ = lowPower.update(reading(0.2), lowPowerMode: false)
        precondition(!lowPower.update(reading(0.2), lowPowerMode: true), "Low Power Mode: never thermal")
        precondition(!lowPower.update(reading(0.2), lowPowerMode: true))

        var gpu = SlowdownDetector()
        for _ in 0..<4 { precondition(!gpu.update(reading(0.3), lowPowerMode: false, cause: false), "No thermal reason: frame pacing") }
        print("OK: slowdown confirmed over 2 readings, hot, busy, with a reason; left over 2 readings, at once when cool or in Low Power Mode.")
    }

    /// A busy GPU takes power from the cores: their clock is compared only with the full-load clock learned
    /// under the same GPU load, never a GPU-quiet clock against a GPU-busy reading.
    static func checkPowerSharing() {
        let sampler = ThrottlingSampler(detailed: true, defaults: nil, model: "Sharing")
        func read(cpu: Double, gpuActivity: Double, temperature: Double, at time: TimeInterval) -> ThrottlingSnapshot {
            sampler.record(pressure: .nominal,
                           frequencies: FrequencySnapshot(
                               clusters: [ClockDomainSnapshot(frequencyMHz: cpu, maximumMHz: 4608, activity: 1)],
                               gpu: ClockDomainSnapshot(frequencyMHz: 1400, maximumMHz: 1620, activity: gpuActivity),
                               gpuThermalLimit: 0),
                           cpuTemperature: temperature, gpuTemperature: temperature, lowPowerMode: false, at: time)
        }
        precondition(read(cpu: 4400, gpuActivity: 0.05, temperature: 60, at: 0).cpu.fullLoadMHz == 4400, "GPU quiet: learned")
        precondition(read(cpu: 3500, gpuActivity: 1, temperature: 65, at: 2).cpu.fullLoadMHz == 3500,
                     "GPU busy: its own full-load clock")
        // Hot, GPU still busy, 3% below the GPU-busy clock: power sharing, not heat (20% below GPU quiet).
        for time in stride(from: 4.0, through: 12, by: 2) {
            let snapshot = read(cpu: 3400, gpuActivity: 1, temperature: 95, at: time)
            precondition(!snapshot.cpu.slowed && snapshot.level == .nominal, "\(time) s: sharing called heat")
        }
        precondition(read(cpu: 3400, gpuActivity: 0.3, temperature: 95, at: 14).cpu.reduction == nil, "GPU half busy: no comparison")
        _ = read(cpu: 2900, gpuActivity: 1, temperature: 96, at: 16)
        precondition(read(cpu: 2900, gpuActivity: 1, temperature: 96, at: 18).cpu.slowed, "17% below the GPU-busy clock: heat")
        print("OK: cores compared only with the full-load clock learned under the same GPU load.")
    }

    /// Each interval counts at the level of the reading that starts it; gaps are pauses, never throttled time.
    static func checkTracker() {
        var tracker = ThrottlingTracker()
        tracker.record(throttled: false, at: 0)
        tracker.record(throttled: true, at: 2)
        precondition(tracker.sessionTotal == 0 && tracker.episode(at: 2) == 0, "The interval before belongs to the old level")
        tracker.record(throttled: true, at: 4)
        tracker.record(throttled: true, at: 14)
        precondition(tracker.sessionTotal == 12 && tracker.episode(at: 14) == 12)
        tracker.record(throttled: false, at: 24)
        precondition(tracker.sessionTotal == 22 && tracker.episode(at: 24) == nil, "Ends with the first reading below")
        tracker.record(throttled: true, at: 26)
        tracker.record(throttled: true, at: 126)
        precondition(tracker.sessionTotal == 22 && tracker.episode(at: 126) == 0, "A gap over 25 s is not counted")
        tracker.record(throttled: nil, at: 128)
        precondition(tracker.episode(at: 128) == nil && tracker.sessionTotal == 22, "Unknown level ends the episode")
        tracker.record(throttled: true, at: 130)
        tracker.record(throttled: true, at: 129)
        precondition(tracker.sessionTotal == 22, "Time going backwards is a gap")

        let brief = ThrottlingSampler(detailed: false, defaults: nil, model: "Check")
            .record(pressure: .heavy, frequencies: FrequencySnapshot(), cpuTemperature: 95, gpuTemperature: 95,
                    lowPowerMode: false, at: 0)
        precondition(brief.level == .active && brief.cpu.clockMHz == nil && brief.episode == nil,
                     "Mac with fans: the pressure only, for the status line")
        print("OK: episodes and session time, gaps and unknown levels.")
    }

    /// Replays a real run: an M5 Pro at full CPU and GPU load for 5 min (Tests/Fixtures). The hardware slowed
    /// the cores by up to 40% while macOS still said Nominal: the measured path must catch it, and must not
    /// fire before the chip is hot.
    static func checkRealStress() throws {
        let text = try String(contentsOfFile: "Tests/Fixtures/throttling-m5pro-stress.tsv", encoding: .utf8)
        let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.dropFirst().map { $0.split(separator: "\t") }
        precondition(rows.count > 100, "Fixture read")
        let sampler = ThrottlingSampler(detailed: true, defaults: nil, model: "Fixture")
        var firstCPU: Int?, firstGPU: Int?
        var last = ThrottlingSnapshot()
        for row in rows {
            let seconds = Int(row[0])!
            let pressure: ThermalPressure = ["Nominal": .nominal, "Moderate": .moderate, "Heavy": .heavy][String(row[1])]!
            let number = { (index: Int) in Double(row[index])! }
            let frequencies = FrequencySnapshot(
                clusters: [ClockDomainSnapshot(frequencyMHz: number(4), maximumMHz: 4608, activity: number(5))],
                gpu: ClockDomainSnapshot(frequencyMHz: number(6), maximumMHz: 1620, activity: number(7)),
                gpuThermalLimit: number(8))
            last = sampler.record(pressure: pressure, frequencies: frequencies, cpuTemperature: number(2),
                                  gpuTemperature: number(3), lowPowerMode: false, at: TimeInterval(seconds))
            precondition(last.level != nil)
            if seconds <= 31 { precondition(last.level == .nominal, "\(seconds) s: no slowdown before the chip is hot") }
            if pressure >= .heavy { precondition(last.level! >= .active) }
            if last.cpu.slowed, firstCPU == nil { firstCPU = seconds; precondition(pressure == .nominal) }
            if last.gpu.slowed, firstGPU == nil { firstGPU = seconds }
            // Under 10% below full load the GPU is not called slowed, even with its controller limiting it.
            if seconds < 113 { precondition(!last.gpu.slowed, "\(seconds) s: GPU only a few % down") }
        }
        precondition(last.cpu.fullLoadMHz == 4608 && last.gpu.fullLoadMHz == 1620, "Full-load clocks learned in the first seconds")
        guard let firstCPU, let firstGPU else { preconditionFailure("The measured slowdowns must be caught") }
        precondition((33...45).contains(firstCPU) && (115...125).contains(firstGPU))
        print("OK: real M5 Pro run, CPU slowed caught at \(firstCPU) s and GPU at \(firstGPU) s while macOS said Nominal; "
              + "throttled \(Int(last.sessionTotal)) s of \(rows.count * 2) s.")
    }

    static func checkLiveReading() async throws {
        let sampler = ThrottlingSampler(detailed: true, defaults: nil)
        let frequencies = FrequencySampler(gpuThermalLimit: true)
        let temperatures = TemperatureSampler()
        frequencies.prime()
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(400))
            let clocks = frequencies.sample()
            let live = sampler.sample(frequencies: clocks, temperatures: temperatures.sample(),
                                      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
            if let limit = clocks.gpuThermalLimit { precondition((0...1).contains(limit)) }
            print("Real reading: pressure \(live.pressure?.name ?? "unreadable"), level \(live.level.map { "\($0)" } ?? "none read"), "
                  + "fastest cores \(live.cpu.clockMHz ?? -1) MHz at \(live.cpu.activity ?? -1), \(live.cpu.temperature ?? -1) °C, "
                  + "GPU thermal limit \(clocks.gpuThermalLimit.map { "\($0)" } ?? "not read"), Low Power Mode \(live.lowPowerModeEnabled)")
            if CommandLine.arguments.contains("--require-pressure") {
                precondition(live.pressure != nil, "The thermal pressure must be readable on this Mac")
            }
            if CommandLine.arguments.contains("--require-clocks") {
                precondition(clocks.gpuThermalLimit != nil, "PWRCTRL expected on this chip")
                precondition(live.cpu.temperature != nil && live.gpu.temperature != nil, "CPU and GPU temperatures expected")
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--watch"),
           let seconds = CommandLine.arguments.dropFirst(index + 1).first.flatMap(Double.init) {
            try await watch(seconds: seconds, sampler: sampler, frequencies: frequencies, temperatures: temperatures)
        }
    }

    /// Validation on a real Mac under load: one line every 2 s, to set beside
    /// `sudo powermetrics --samplers thermal,cpu_power,gpu_power -i 2000` (Docs/Throttling.md).
    static func watch(seconds: Double, sampler: ThrottlingSampler, frequencies: FrequencySampler,
                      temperatures: TemperatureSampler) async throws {
        func text(_ value: Double?, _ digits: Int = 0) -> String { value.map { String(format: "%.\(digits)f", $0) } ?? "-" }
        print(["time", "pressure", "verdict", "cpuMHz", "cpuBusy", "cpuFullLoad", "cpuTemp", "cpuSlowed",
               "gpuMHz", "gpuBusy", "gpuFullLoad", "gpuTemp", "gpuThermalLimit", "gpuSlowed", "lowPower", "episode"]
            .joined(separator: "\t"))
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .seconds(seconds) {
            try await Task.sleep(for: .seconds(2))
            let clocks = frequencies.sample()
            let live = sampler.sample(frequencies: clocks, temperatures: temperatures.sample(),
                                      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
            let elapsed = (ContinuousClock.now - start).components.seconds
            print([
                "\(elapsed)", live.pressure?.name ?? "unreadable", live.level.map { "\($0)" } ?? "-",
                text(live.cpu.clockMHz), text(live.cpu.activity, 2), text(live.cpu.fullLoadMHz), text(live.cpu.temperature, 1),
                "\(live.cpu.slowed)",
                text(live.gpu.clockMHz), text(live.gpu.activity, 2), text(live.gpu.fullLoadMHz), text(live.gpu.temperature, 1),
                text(live.gpuThermalLimit, 2), "\(live.gpu.slowed)", "\(live.lowPowerModeEnabled)", text(live.episode)
            ].joined(separator: "\t"))
            fflush(stdout)
        }
    }
}
