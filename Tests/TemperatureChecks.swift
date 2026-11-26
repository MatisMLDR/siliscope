import Foundation

@main
struct TemperatureChecks {
    static func main() {
        // Binary readings: little-endian Float32, signed big-endian, wrong sizes.
        precondition(SMCTemperatureDecoder.decode(type: 0x666c7420, bytes: [0, 0, 0x2a, 0x42]) == 42.5)
        precondition(SMCTemperatureDecoder.decode(type: 0x73703738, bytes: [0x2a, 0x80]) == 42.5)
        precondition(SMCTemperatureDecoder.decode(type: 0x73703738, bytes: [0xfe, 0x80]) == -1.5)
        precondition(SMCTemperatureDecoder.decode(type: 0x666c7420, bytes: [0, 0, 0x80, 0x7f]) == nil)
        precondition(SMCTemperatureDecoder.decode(type: 0x666c7420, bytes: [0, 0, 0xc0, 0x7f]) == nil)
        precondition(SMCTemperatureDecoder.decode(type: 0x666c7420, bytes: [0, 0]) == nil)
        precondition(SMCTemperatureDecoder.decode(type: 0x696f6674, bytes: [0, 0, 0, 0]) == nil)

        // Unavailable M3 keys must give way to the alternate sensors.
        let alternate: [String: Double] = [
            "Tp01": 80, "Tp05": 70, "Te05": 60,
            "Tg0D": 50, "Tg0P": 60, "Tf14": 0,
            "TB0T": 0, "TB1T": 35, "TB2T": 25,
            "TH0T": 45, "TH0x": 95
        ]
        let fallback = TemperatureSampler.readTemperatures(chipName: "Apple M3", read: { alternate[$0] })
        precondition(fallback.cpu == 70 && fallback.gpu == 55)
        precondition(fallback.battery == 35 && fallback.ssd == 45, "Never average battery/SSD sensors with different roles")

        let primary = alternate.merging(["Tf04": 100, "Tf09": 90, "Tf14": 40]) { _, new in new }
        let selected = TemperatureSampler.readTemperatures(chipName: "Apple M3", read: { primary[$0] })
        precondition(abs(selected.cpu! - 250.0 / 3) < 0.0001 && selected.gpu == 40, "Never add up the main and alternate catalogs")

        let invalid: [String: Double] = ["Tp01": .nan, "Tp05": .infinity, "Te05": -2, "Tg0D": 0, "TB0T": 65535, "TH0T": 255]
        let absent = TemperatureSampler.readTemperatures(chipName: "Apple M3", read: { invalid[$0] })
        precondition(absent.cpu == nil && absent.gpu == nil && absent.battery == nil && absent.ssd == nil)
        precondition(Fmt.temperature(nil) == "Unavailable" && Fmt.temperature(.nan) == "Unavailable")
        precondition(Fmt.temperature(42.5).contains("°C"))
        precondition(ThermalCondition(.nominal) == .normal && ThermalCondition(.fair) == .elevated)
        precondition(ThermalCondition(.serious) == .serious && ThermalCondition(.critical) == .critical)
        checkCatalogsAndHID()
        print("OK: decoding, missing/invalid sensors, selection and thermal state.")

        let sampler = TemperatureSampler()
        let dump = CommandLine.arguments.contains("--dump-sensors")
        for _ in 0..<2 {
            let started = ContinuousClock.now
            let live = sampler.sample(inventory: dump)
            print("Real reading: CPU \(Fmt.temperature(live.cpu)), GPU \(Fmt.temperature(live.gpu)), battery \(Fmt.temperature(live.battery)), SSD \(Fmt.temperature(live.ssd)), state \(live.condition.label)")
            if CommandLine.arguments.contains("--require-sensors") {
                precondition(live.cpu != nil && live.gpu != nil && live.battery != nil && live.ssd != nil, "All four temperatures must be readable on the validation Mac")
            }
            precondition(live.condition != .unknown)
            if dump {
                print("Collection: \(started.duration(to: .now)), \(live.sensors.count) sensors")
                print("CPU sensors used: \(live.cpuSensors.map(\.id).joined(separator: ", "))")
                print("GPU sensors used: \(live.gpuSensors.map(\.id).joined(separator: ", "))")
                for sensor in live.sensors {
                    print("\(sensor.source.rawValue) | \(sensor.group.rawValue) | \(sensor.key) | \(sensor.celsius)")
                }
            }
        }

        // Normal reading (summaries only) and full inventory: same sensors used, same lines shown.
        let summarySampler = TemperatureSampler()
        let inventorySampler = TemperatureSampler()
        _ = summarySampler.sample()
        _ = inventorySampler.sample(inventory: true)
        var started = ContinuousClock.now
        let summary = summarySampler.sample()
        let summaryTime = started.duration(to: .now)
        started = ContinuousClock.now
        let inventory = inventorySampler.sample(inventory: true)
        let inventoryTime = started.duration(to: .now)
        precondition(displayedShape(summary) == displayedShape(inventory),
                     "The summary reading must use the same sensors as the full inventory")
        print("OK: summaries match the inventory (\(summary.sensors.count) reads in \(summaryTime) against \(inventory.sensors.count) in \(inventoryTime)).")
    }

    /// What the panel shows, without the values that change from one reading to the next.
    static func displayedShape(_ snapshot: TemperatureSnapshot) -> [String] {
        let fields: [Double?] = [snapshot.cpu, snapshot.gpu, snapshot.battery, snapshot.ssd, snapshot.ambient,
                                 snapshot.airflowLeft, snapshot.airflowRight, snapshot.wifi, snapshot.performance,
                                 snapshot.efficiency, snapshot.superCPU, snapshot.cpuMaximum, snapshot.gpuMaximum]
        return fields.map { $0 == nil ? "nil" : "value" } + snapshot.cpuSensors.map(\.id) + ["|"] + snapshot.gpuSensors.map(\.id)
    }

    /// Everything the panel shows, values included.
    static func displayed(_ snapshot: TemperatureSnapshot) -> [String] {
        let fields: [Double?] = [snapshot.cpu, snapshot.gpu, snapshot.battery, snapshot.ssd, snapshot.ambient,
                                 snapshot.airflowLeft, snapshot.airflowRight, snapshot.wifi, snapshot.performance,
                                 snapshot.efficiency, snapshot.superCPU, snapshot.cpuMaximum, snapshot.gpuMaximum]
        return fields.map { $0.map { "\($0)" } ?? "nil" } + snapshot.cpuSensors.map(\.id) + ["|"] + snapshot.gpuSensors.map(\.id)
    }

    static func checkCatalogsAndHID() {
        func sample(_ chip: String, _ values: [String: Double], hid: [String: Double] = [:]) -> TemperatureSnapshot {
            TemperatureSampler.readTemperatures(chipName: chip, discoveredKeys: Array(values.keys), hidValues: hid, read: { values[$0] })
        }
        let m1 = sample("Apple M1 Max", ["Tp01": 80, "Tp09": 40, "Te05": 120, "Tg05": 55, "Tg0f": 100, "Tm02": 35])
        precondition(m1.cpu == 60 && m1.performance == 80 && m1.efficiency == 40 && m1.gpu == 55)
        precondition(m1.sensors.first { $0.key == "Tm02" }?.group == .memory)
        let m2 = sample("Apple M2", ["Tp01": 80, "Tp0H": 140, "Tp1h": 40, "Tg05": 100, "Tg0f": 50])
        precondition(m2.cpu == 60 && m2.gpu == 50, "Never borrow the keys of another generation")
        let m4Values = ["Tp0V": 70.0, "Tp0Y": 80, "Tp0e": 90, "Te09": 40, "Tg0G": 30, "Tg1U": 110, "Tg0k": 50]
        let m4 = sample("Apple M4", m4Values)
        let m4Pro = sample("Apple M4 Pro", m4Values)
        precondition(m4.performance == 80 && m4.cpu == 70 && m4.gpu == 40 && m4.gpuMaximum == 50)
        precondition(m4Pro.gpu == 80 && m4Pro.gpuMaximum == 110)
        let m5 = sample("Apple M5 Max", ["Tp00": 100, "Tp0O": 80, "Tp01": 140, "Tg1c": 60])
        precondition(m5.cpu == 90 && m5.superCPU == 100 && m5.performance == 80 && m5.gpu == 60)
        precondition(m5.ambient == nil && m5.airflowLeft == nil && m5.wifi == nil, "Environment sensors missing: nothing made up")
        // Environment read on Mac17,9: air near the lid, airflow, Wi-Fi; kept out of the CPU/GPU averages.
        let enclosure = sample("Apple M5 Pro", ["Tp00": 50, "TAOL": 28.6, "TaLP": 39.1, "TaRF": 39.5, "TW0P": 40.1])
        precondition(enclosure.ambient == 28.6 && enclosure.airflowLeft == 39.1 && enclosure.airflowRight == 39.5 && enclosure.wifi == 40.1)
        precondition(enclosure.cpu == 50 && enclosure.gpu == nil)
        precondition(enclosure.sensors.first { $0.key == "TAOL" }?.group == .system)
        let hid = ["pACC MTR Temp Sensor0": 80.0, "eACC MTR Temp Sensor0": 40,
                   "GPU MTR Temp Sensor0": 55, "ANE MTR Temp Sensor0": 48,
                   "ISP MTR Temp Sensor0": 42, "SOC MTR Temp Sensor0": 50,
                   "PMU tdie0": 35, "NAND CH0 temp": 45, "NAND CH1 temp": 50,
                   "PMU2 tdie1": 44, "PMU tcal": 51.85, "PMU2 tcal": 51.85,
                   "gas gauge battery": 32, "GPU MTR Temp Sensor99": .nan,
                   "pACC MTR Temp SensorUnknown": 149]
        let hidOnly = sample("Apple M9", ["Tp01": 149, "Tf99": 150, "TH0x": 95, "TB1T": 36], hid: hid)
        precondition(hidOnly.cpu == 60 && hidOnly.gpu == 55 && hidOnly.battery == 32 && hidOnly.ssd == 45)
        precondition(hidOnly.cpuMaximum == 80 && hidOnly.sensors.first { $0.key == "Tp01" }?.group == .unknown)
        precondition(hidOnly.sensors.first { $0.key == "ANE MTR Temp Sensor0" }?.group == .ane)
        precondition(hidOnly.sensors.first { $0.key == "ISP MTR Temp Sensor0" }?.group == .isp)
        precondition(hidOnly.sensors.first { $0.key == "SOC MTR Temp Sensor0" }?.group == .soc)
        precondition(hidOnly.sensors.first { $0.key == "PMU2 tdie1" }?.group == .power)
        precondition(hidOnly.calibrations.count == 2 && !hidOnly.sensors.contains { $0.key.hasSuffix("tcal") })
        // M6: three tiers, catalog shared with Pro/Max; Ultra: the catalog of its generation.
        let m6Values = ["Tp0j": 90.0, "Tp0m": 70, "Te07": 50, "Tg1e": 60, "Tg0a": 40, "Tp01": 140]
        for chip in ["Apple M6", "Apple M6 Pro", "Apple M6 Max"] {
            let m6 = sample(chip, m6Values)
            precondition(m6.superCPU == 90 && m6.performance == 70 && m6.efficiency == 50, "Three CPU families (\(chip))")
            precondition(m6.cpu == 70 && m6.gpu == 50 && m6.gpuMaximum == 60, "M6 catalog (\(chip))")
        }
        let m1Ultra = sample("Apple M1 Ultra", ["Tp01": 80, "Tp09": 40, "Tg05": 55])
        precondition(m1Ultra.cpu == 60 && m1Ultra.gpu == 55, "M1 Ultra: M1 catalog")
        let m3Ultra = sample("Apple M3 Ultra", ["Tf04": 70, "Te05": 50, "Tf14": 45])
        precondition(m3Ultra.cpu == 60 && m3Ultra.gpu == 45, "M3 Ultra: M3 catalog")
        // Bogus GPU reading of an M2 Ultra (macmon #68): left out of the averages.
        let cold = sample("Apple M2 Ultra", ["Tp01": 60, "Tg0f": 5, "Tg0j": 50])
        precondition(cold.gpu == 50 && cold.gpuSensors.count == 1, "Under 10 °C: reading rejected")
        precondition(!TemperatureSampler.valid(9.9) && TemperatureSampler.valid(10) && !TemperatureSampler.valid(150.1))
        let unknown = sample("Apple M10", ["Tp01": 140, "Tp09": 40])
        precondition(unknown.cpu == nil && unknown.sensors.allSatisfy { $0.group == .unknown })
        let mixed = sample("Apple M3", ["Tf04": 100, "Tf09": 90, "Tp01": 10, "Te05": 60, "Tf14": 70], hid: hid)
        precondition(abs(mixed.cpu! - 250.0 / 3) < 0.0001 && mixed.cpuSensors.count == 3 && mixed.gpu == 70)
        precondition(mixed.cpuMaximum == 100 && mixed.performance == 95 && mixed.efficiency == 60)
        let invalidHID = sample("Apple M3", [:], hid: ["pACC MTR Temp Sensor0": .infinity, "GPU MTR Temp Sensor0": 0, "gas gauge battery": 255])
        precondition(invalidHID.sensors.isEmpty && invalidHID.cpu == nil && invalidHID.gpu == nil)
        let intel = sample("Intel Core i7", ["TCAD": 70, "TC0D": 60, "TGDD": 55, "Tp01": 140])
        precondition(intel.cpu == 70 && intel.gpu == 55 && intel.cpuSensors.count == 1)
        precondition(sample("Intel Core i7", ["TC0F": 65]).cpu == 65)
        precondition(Set(mixed.sensors.map(\.id)).count == mixed.sensors.count)

        // HID filtered to the names the summaries need: same display as the full HID, with or without SMC.
        for (chip, smc) in [("Apple M9", ["Tp01": 149.0, "Tf99": 150, "TH0x": 95, "TB1T": 36]),
                            ("Apple M3", ["Tf04": 100, "Tf09": 90, "Tp01": 10, "Te05": 60, "Tf14": 70]),
                            ("Apple M5 Pro", ["Tp00": 50, "TAOL": 28.6, "TaLP": 39.1]),
                            ("Apple M3", [:])] {
            var asked: [String] = []
            let filtered = TemperatureSampler.readTemperatures(chipName: chip, hid: { wanted in
                hid.filter { wanted($0.key) }.also { asked = $0.keys.sorted() }
            }, read: { smc[$0] })
            let full = TemperatureSampler.readTemperatures(chipName: chip, hidValues: hid, read: { smc[$0] })
            precondition(displayed(filtered) == displayed(full), "HID filter has no effect on the display (\(chip))")
            precondition(!asked.contains("ANE MTR Temp Sensor0") && !asked.contains("PMU tdie0"),
                         "Sensors outside the summaries are not read")
        }
        print("OK: M1–M6/Ultra/Intel catalogs, GPU variants, HID fallback, unknowns left out, no double count.")
    }
}

private extension Dictionary {
    func also(_ body: (Self) -> Void) -> Self {
        body(self)
        return self
    }
}
