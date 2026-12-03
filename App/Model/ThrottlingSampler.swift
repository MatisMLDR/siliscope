import Foundation
import notify

/// macOS thermal pressure levels, from <libkern/OSThermalNotification.h> (macOS values 0–4; iOS uses
/// others). The level powermetrics prints as "Current pressure level", read here without root.
/// Why this signal and not `ProcessInfo.thermalState`: Docs/Throttling.md.
enum ThermalPressure: UInt64, Sendable, Comparable {
    case nominal = 0, moderate, heavy, trapping, sleeping

    /// Apple's name, as powermetrics prints it: never translated.
    var name: String {
        switch self {
        case .nominal: "Nominal"
        case .moderate: "Moderate"
        case .heavy: "Heavy"
        case .trapping: "Trapping"
        case .sleeping: "Sleeping"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What the panel says about throttling. Moderate pressure is only "possible": macOS has not
/// necessarily slowed anything down yet. From Heavy on, it lowers clocks and power. A slowdown measured
/// on the clocks is "active" too, even at Nominal pressure.
enum ThrottlingLevel: Int, Sendable, Comparable, CaseIterable {
    case nominal, possible, active, severe, critical

    init(_ pressure: ThermalPressure) {
        switch pressure {
        case .nominal: self = .nominal
        case .moderate: self = .possible
        case .heavy: self = .active
        case .trapping: self = .severe
        case .sleeping: self = .critical
        }
    }

    /// The Mac runs slower because of heat.
    var isThrottling: Bool { self >= .active }

    var label: String {
        switch self {
        case .nominal: String(localized: "None", comment: "Throttling level")
        case .possible: String(localized: "Possible", comment: "Throttling level")
        case .active: String(localized: "Active", comment: "Throttling level")
        case .severe: String(localized: "Severe", comment: "Throttling level")
        case .critical: String(localized: "Critical", comment: "Throttling level")
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One clock domain measured under load: the fastest core group or the GPU.
struct DomainEvidence: Sendable {
    /// Average clock and activity over the last interval.
    var clockMHz: Double?
    var activity: Double?
    /// Clock of this domain at full load, learned on this Mac (`FullLoadClock`).
    var fullLoadMHz: Double?
    /// Average of its sensors (Docs/Temperatures.md).
    var temperature: Double?
    /// Slowdown confirmed by `SlowdownDetector`.
    var slowed = false

    /// How far below its full-load clock the domain runs. Only when it is busy enough to run at that
    /// clock: below, a low clock is normal DVFS. Never negative.
    var reduction: Double? {
        guard let clockMHz, let fullLoadMHz, fullLoadMHz > 0,
              let activity, activity >= ThrottlingSnapshot.busy else { return nil }
        return max(0, 1 - clockMHz / fullLoadMHz)
    }
}

struct ThrottlingSnapshot: Sendable {
    /// Busy enough for a domain to run at its full-load clock.
    static let busy = 0.9

    /// nil: unreadable, never taken for Nominal.
    var pressure: ThermalPressure?
    var cpu = DomainEvidence()
    var gpu = DomainEvidence()
    /// Share of the GPU's working time its power controller spent in a thermal limit (IOReport `PWRCTRL`:
    /// `PWR_ZONE`, `FAST_DIE`, `CLTMLIMI`). nil: not read (Mac with fans) or channel missing.
    var gpuThermalLimit: Double?
    var lowPowerModeEnabled = false
    /// Observed length of the throttling episode in progress.
    var episode: TimeInterval?
    /// Time observed throttled since launch.
    var sessionTotal: TimeInterval = 0

    /// A slowdown measured on the clocks, whatever the pressure says: the hardware can slow the chip down
    /// before macOS raises its level (Docs/Throttling.md).
    var measured: Bool { cpu.slowed || gpu.slowed }

    /// nil when the pressure cannot be read and nothing was measured.
    var level: ThrottlingLevel? {
        let floor: ThrottlingLevel? = measured ? .active : nil
        guard let pressure else { return floor }
        return max(ThrottlingLevel(pressure), floor ?? .nominal)
    }

    /// The domain the footnote shows: a slowed one (the more reduced first), otherwise the CPU.
    var shownDomainIsGPU: Bool {
        guard gpu.slowed else { return false }
        return !cpu.slowed || (gpu.reduction ?? 0) > (cpu.reduction ?? 0)
    }

    /// The reduction shown next to a clock: only once heat is involved, and never in Low Power Mode,
    /// which lowers the clocks on its own.
    func shownReduction(_ domain: DomainEvidence) -> Double? {
        guard let level, level >= .possible, !lowPowerModeEnabled else { return nil }
        return domain.reduction
    }
}

/// Confirms a slowdown measured on one domain, so a single odd reading never changes the verdict.
/// Enters after 2 readings in a row at least 10% below the full-load clock, while busy, hot (80 °C or
/// more: no Apple silicon chip throttles below) and without Low Power Mode. Leaves after 2 readings in a
/// row under 5%, or 2 without enough load; at once under 75 °C or with Low Power Mode.
struct SlowdownDetector: Sendable {
    static let enter = 0.10
    static let exit = 0.05
    static let hot = 80.0
    static let cooled = 75.0
    static let confirmations = 2

    private(set) var slowed = false
    private var strikes = 0
    private var recoveries = 0
    private var quiet = 0

    /// `cause`: an extra condition to enter (GPU: its power controller blames heat).
    mutating func update(_ domain: DomainEvidence, lowPowerMode: Bool, cause: Bool = true) -> Bool {
        guard !lowPowerMode else { reset(); return false }
        guard let reduction = domain.reduction else {
            quiet += 1
            if quiet >= Self.confirmations { reset() }
            return slowed
        }
        quiet = 0
        // A missing temperature never confirms heat.
        let temperature = domain.temperature ?? -.infinity
        if slowed {
            if temperature < Self.cooled { reset(); return false }
            recoveries = reduction < Self.exit ? recoveries + 1 : 0
            if recoveries >= Self.confirmations { reset() }
        } else if reduction >= Self.enter, temperature >= Self.hot, cause {
            strikes += 1
            slowed = strikes >= Self.confirmations
        } else {
            strikes = 0
        }
        return slowed
    }

    private mutating func reset() {
        slowed = false
        strikes = 0
        recoveries = 0
        quiet = 0
    }
}

/// Throttled time, from consecutive readings. Each interval counts at the level of the reading that
/// starts it. A gap longer than `maximumGap` (readings stopped, sleep) is a pause: nothing is
/// extrapolated over it, and an episode still in progress after it starts again.
struct ThrottlingTracker: Sendable {
    static let maximumGap: TimeInterval = 25

    private(set) var sessionTotal: TimeInterval = 0
    private(set) var episodeStart: TimeInterval?
    private var last: (time: TimeInterval, throttled: Bool)?

    /// `throttled` nil: unknown level, which ends the episode.
    mutating func record(throttled: Bool?, at time: TimeInterval) {
        guard let throttled else {
            last = nil
            episodeStart = nil
            return
        }
        if let last, time > last.time, time - last.time <= Self.maximumGap {
            if last.throttled { sessionTotal += time - last.time }
        } else {
            episodeStart = nil
        }
        if !throttled {
            episodeStart = nil
        } else if episodeStart == nil {
            episodeStart = time
        }
        last = (time, throttled)
    }

    func episode(at time: TimeInterval) -> TimeInterval? {
        episodeStart.map { max(0, time - $0) }
    }
}

/// A domain's clock at full load, learned on this Mac: the highest average clock seen while the domain
/// was busy, at Nominal pressure, without Low Power Mode. For the cores, never the top of the DVFS table:
/// it is the boost of a single core, higher than the clock all cores hold together.
struct FullLoadClock {
    /// Stricter than `ThrottlingSnapshot.busy`: an idle core lets the others boost above the all-core clock.
    static let learningActivity = 0.95

    private let defaults: UserDefaults?
    private let key: String
    private(set) var megahertz: Double?

    /// `key`: one per domain and Mac model, e.g. `fullLoadClockMHz.Mac16,13`.
    init(defaults: UserDefaults?, key: String) {
        self.defaults = defaults
        self.key = key
        let saved = defaults?.double(forKey: key) ?? 0
        megahertz = saved > 0 ? saved : nil
    }

    mutating func learn(clockMHz: Double?, activity: Double?, maximumMHz: Double?,
                        pressure: ThermalPressure?, lowPowerMode: Bool) {
        guard pressure == .nominal, !lowPowerMode,
              let clockMHz, clockMHz.isFinite, clockMHz > 0,
              let activity, activity >= Self.learningActivity,
              clockMHz > (megahertz ?? 0) else { return }
        if let maximumMHz, clockMHz > maximumMHz { return }
        megahertz = clockMHz
        defaults?.set(clockMHz, forKey: key)
    }
}

/// Used only by the Sampler actor, at the pace of the other readings. `detailed` (Mac without fans): also
/// the measured slowdowns and the episodes, which only the Throttling tile and the menu bar show.
/// Elsewhere only the pressure is read, for the status line.
final class ThrottlingSampler {
    /// The GPU's power controller must blame heat for at least this share of its working time.
    static let gpuThermalCause = 0.5

    /// The cores share the chip's power with the GPU: with the GPU busy they run flat out at a lower
    /// clock, cool or not. So the cores have two full-load clocks, GPU quiet (under 20% busy) and GPU busy
    /// (50% or more), each compared only with readings under the same GPU load. In between, or with the
    /// GPU load unknown, the cores are not compared.
    enum GPULoad: Sendable {
        case quiet, busy

        init?(activity: Double?) {
            guard let activity else { return nil }
            if activity < 0.2 { self = .quiet } else if activity >= 0.5 { self = .busy } else { return nil }
        }
    }

    private let reader = ThermalPressureReader()
    private let detailed: Bool
    private var cpuClock: FullLoadClock
    private var cpuClockWithGPU: FullLoadClock
    private var gpuClock: FullLoadClock
    private var cpuDetector = SlowdownDetector()
    private var gpuDetector = SlowdownDetector()
    private var tracker = ThrottlingTracker()

    init(detailed: Bool, defaults: UserDefaults? = .standard,
         model: String = Sysctl.string("hw.model") ?? "Mac") {
        self.detailed = detailed
        let store = detailed ? defaults : nil
        cpuClock = FullLoadClock(defaults: store, key: "fullLoadClockMHz.\(model)")
        cpuClockWithGPU = FullLoadClock(defaults: store, key: "fullLoadClockWithGPUMHz.\(model)")
        gpuClock = FullLoadClock(defaults: store, key: "fullLoadGPUClockMHz.\(model)")
    }

    func sample(frequencies: FrequencySnapshot, temperatures: TemperatureSnapshot, lowPowerMode: Bool) -> ThrottlingSnapshot {
        record(pressure: reader.sample(), frequencies: frequencies,
               cpuTemperature: temperatures.cpu, gpuTemperature: temperatures.gpu,
               lowPowerMode: lowPowerMode, at: Self.now())
    }

    /// Everything but the notify reading: also used by the checks.
    func record(pressure: ThermalPressure?, frequencies: FrequencySnapshot,
                cpuTemperature: Double?, gpuTemperature: Double?,
                lowPowerMode: Bool, at time: TimeInterval) -> ThrottlingSnapshot {
        var snapshot = ThrottlingSnapshot(pressure: pressure, lowPowerModeEnabled: lowPowerMode)
        guard detailed else { return snapshot }
        let cores = frequencies.cluster(0), gpu = frequencies.gpu
        let cpuFullLoad: Double?
        switch GPULoad(activity: gpu.activity) {
        case .quiet:
            cpuClock.learn(clockMHz: cores.frequencyMHz, activity: cores.activity, maximumMHz: cores.maximumMHz,
                           pressure: pressure, lowPowerMode: lowPowerMode)
            cpuFullLoad = cpuClock.megahertz
        case .busy:
            cpuClockWithGPU.learn(clockMHz: cores.frequencyMHz, activity: cores.activity, maximumMHz: cores.maximumMHz,
                                  pressure: pressure, lowPowerMode: lowPowerMode)
            cpuFullLoad = cpuClockWithGPU.megahertz
        case nil:
            cpuFullLoad = nil
        }
        gpuClock.learn(clockMHz: gpu.frequencyMHz, activity: gpu.activity, maximumMHz: gpu.maximumMHz,
                       pressure: pressure, lowPowerMode: lowPowerMode)
        snapshot.cpu = DomainEvidence(clockMHz: cores.frequencyMHz, activity: cores.activity,
                                      fullLoadMHz: cpuFullLoad, temperature: cpuTemperature)
        snapshot.gpu = DomainEvidence(clockMHz: gpu.frequencyMHz, activity: gpu.activity,
                                      fullLoadMHz: gpuClock.megahertz, temperature: gpuTemperature)
        snapshot.gpuThermalLimit = frequencies.gpuThermalLimit
        snapshot.cpu.slowed = cpuDetector.update(snapshot.cpu, lowPowerMode: lowPowerMode)
        // Without the controller's reason, a busy GPU at a lower clock may just be pacing its frames.
        snapshot.gpu.slowed = gpuDetector.update(snapshot.gpu, lowPowerMode: lowPowerMode,
                                                 cause: (frequencies.gpuThermalLimit ?? 0) >= Self.gpuThermalCause)
        tracker.record(throttled: snapshot.level?.isThrottling, at: time)
        snapshot.episode = tracker.episode(at: time)
        snapshot.sessionTotal = tracker.sessionTotal
        return snapshot
    }

    /// Monotonic time that keeps counting during sleep, like the frequency intervals: a night of sleep
    /// is a gap, never throttled time.
    static func now() -> TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
    }
}

/// Direct notify(3) reading: no powermetrics, no helper, no root. Same approach as mactop
/// (`getThermalState`), MacThrottle and Bazel.
private final class ThermalPressureReader {
    private var token: Int32?

    deinit {
        if let token { notify_cancel(token) }
    }

    func sample() -> ThermalPressure? {
        if token == nil {
            var candidate: Int32 = -1
            guard notify_register_check(kOSThermalNotificationPressureLevelName, &candidate) == NOTIFY_STATUS_OK
            else { return nil }
            token = candidate
        }
        guard let token else { return nil }
        // A failed reading is never level 0 (Nominal).
        var state: UInt64 = .max
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else {
            notify_cancel(token)
            self.token = nil
            return nil
        }
        return ThermalPressure(rawValue: state)
    }
}
