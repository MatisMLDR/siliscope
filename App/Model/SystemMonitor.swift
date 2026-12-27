import AppKit
import Foundation
import Observation

struct SystemSnapshot: Sendable {
    var cpu: CPUSnapshot
    var memory: MemorySnapshot
    var gpu: Double?
    var temperatures: TemperatureSnapshot
    var lowPowerModeEnabled: Bool
    var frequencies: FrequencySnapshot
    var storage: StorageSnapshot?
    var fans: [FanReading] = []
    var throttling = ThrottlingSnapshot()
}

struct ProcessesSnapshot: Sendable {
    var apps: [AppUsage]
    var simulators: [SimulatorUsage]
    var groups: [ProcessGroup]?
}

/// Every reading happens here, off the main thread.
private actor Sampler {
    private var cpu = CPUSampler()
    private let gpu = GPUSampler()
    private var processes = ProcessSampler()
    private var simulators = SimulatorSampler()
    private var catalog = ProcessCatalog()
    private let temperatures = TemperatureSampler()
    private let frequencies: FrequencySampler
    private let storage = StorageSampler()
    private let fans = FanSampler()
    private let throttling: ThrottlingSampler
    private var sensorsReadAt: ContinuousClock.Instant?
    private var lastFrequencies = FrequencySnapshot()
    private var lastTemperatures = TemperatureSnapshot()

    /// `fanless`: the panel shows the Throttling tile, so its measurements are read too.
    init(fanless: Bool) {
        frequencies = FrequencySampler(gpuThermalLimit: fanless)
        throttling = ThrottlingSampler(detailed: fanless)
    }

    /// `sensorInterval`: read the clocks and the temperatures only once this much time has passed since
    /// they were last read, and repeat those values in between (nil: every time).
    func sampleSystem(sensorInterval: Duration? = nil) throws -> SystemSnapshot {
        try Task.checkCancellation()
        let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        let now = ContinuousClock.now
        // One second of slack: the readings come with up to 0.5 s of timer tolerance.
        let due = sensorInterval.map { interval in
            sensorsReadAt.map { $0.duration(to: now) >= interval - .seconds(1) } ?? true
        } ?? true
        if due {
            lastFrequencies = frequencies.sample()
            lastTemperatures = temperatures.sample()
            sensorsReadAt = now
        }
        let frequencies = lastFrequencies
        let temperatures = lastTemperatures
        return SystemSnapshot(
            cpu: cpu.sample(), memory: MemorySampler.sample(), gpu: gpu.sample(),
            temperatures: temperatures,
            lowPowerModeEnabled: lowPowerMode,
            frequencies: frequencies,
            storage: storage.sample(),
            fans: fans.sample(),
            throttling: throttling.sample(frequencies: frequencies, temperatures: temperatures, lowPowerMode: lowPowerMode)
        )
    }

    /// `detailed`: also groups every process for the Processes window.
    func sampleProcesses(detailed: Bool, foregroundApps: Set<pid_t>) throws -> ProcessesSnapshot {
        try Task.checkCancellation()
        let sample = processes.sample()
        // Share the already-read process list (CPU, GPU, memory, paths) instead of calling libproc twice.
        let simulators = simulators.sample(from: sample.processes)
        let groups = detailed ? catalog.groups(processes: sample.processes, simulators: simulators, foregroundApps: foregroundApps) : nil
        return ProcessesSnapshot(apps: sample.apps, simulators: simulators, groups: groups)
    }

    func primeCPU() throws {
        try Task.checkCancellation()
        cpu = CPUSampler()
        _ = cpu.sample()
        frequencies.prime()
    }

    func primeProcesses() throws {
        try Task.checkCancellation()
        processes.reset()
        _ = processes.sample()
        simulators.reset()
    }
}

@MainActor
@Observable
final class SystemMonitor {
    static let historyLength = 60
    private static let visibleInterval: Duration = .seconds(2)
    private static let backgroundInterval: Duration = .seconds(10)
    /// Live readings in the menu bar: as often as the open panel.
    private static let menuBarInterval: Duration = .seconds(2)
    private static let backgroundRefreshKey = "backgroundRefreshEnabled"
    private static let percentScaleKey = "percentScale"
    private static let menuBarStyleKey = "menuBarStyle"

    /// Periodic readings that only the panel shows. Always up to date, but the views are notified only
    /// while the panel is open: closed, the hidden popover is neither recomputed nor redrawn on every
    /// background reading (Docs/Performance.md). The menu bar reads them through `onSystemReading`.
    private struct Readings {
        var cpu = CPUSnapshot()
        var memory = MemorySnapshot()
        var gpu: Double?
        var temperatures = TemperatureSnapshot()
        var lowPowerModeEnabled = false
        var frequencies = FrequencySnapshot()
        var storage: StorageSnapshot?
        var fans: [FanReading] = []
        var throttling = ThrottlingSnapshot()
        var cpuHistory: [Double] = []
        var memoryHistory: [Double] = []
        var gpuHistory: [Double] = []
        var fanHistory: [Double] = []
        var apps: [AppUsage] = []
        var simulators: [SimulatorUsage]?
        var uptime: TimeInterval = 0
        var hasSample = false
    }

    @ObservationIgnored private var readings = Readings()

    var cpu: CPUSnapshot { reading(\.cpu) }
    var memory: MemorySnapshot { reading(\.memory) }
    var gpu: Double? { reading(\.gpu) }
    var temperatures: TemperatureSnapshot { reading(\.temperatures) }
    var lowPowerModeEnabled: Bool { reading(\.lowPowerModeEnabled) }
    var frequencies: FrequencySnapshot { reading(\.frequencies) }
    var storage: StorageSnapshot? { reading(\.storage) }
    var fans: [FanReading] { reading(\.fans) }
    /// Thermal pressure on every Mac; the measurements and episodes only without fans.
    var throttling: ThrottlingSnapshot { reading(\.throttling) }
    var cpuHistory: [Double] { reading(\.cpuHistory) }
    var memoryHistory: [Double] { reading(\.memoryHistory) }
    var gpuHistory: [Double] { reading(\.gpuHistory) }
    /// Average fan speed, as a share of their declared maximum.
    var fanHistory: [Double] { reading(\.fanHistory) }
    var apps: [AppUsage] { reading(\.apps) }
    /// nil until the first reading of the open panel arrives.
    var simulators: [SimulatorUsage]? { reading(\.simulators) }
    var uptime: TimeInterval { reading(\.uptime) }
    var hasSample: Bool { reading(\.hasSample) }

    /// Multi-tier time-series history (up to 7 days). Always updated on every system reading; views
    /// observe `historyRevision` instead, which only increments while the History window is visible.
    @ObservationIgnored let historyStore: HistoryStore
    private(set) var historyRevision: UInt64 = 0

    private(set) var simulatorsShuttingDown: Set<String> = []
    /// simctl's message for each simulator whose last shutdown failed, by UDID.
    private(set) var simulatorErrors: [String: String] = [:]
    /// Processes window: every process, grouped; empty while the window is closed.
    private(set) var processGroups: [ProcessGroup] = []
    /// CPU (in % of one core), GPU and memory of each group since the window opened.
    private(set) var processTrends: [String: ProcessTrend] = [:]

    let chipName = Sysctl.string("machdep.cpu.brand_string") ?? "Mac"
    let logicalCores = Int(Sysctl.integer("hw.logicalcpu") ?? 0)
    /// Core groups and GPU cores of this Mac; injectable to measure the panel for another chip.
    let chip: ChipInfo
    /// 0 on a Mac without fans (MacBook Air): no Fans tile.
    let fanCount: Int
    /// Decides the tile layout: fixed at launch, so the panel never rearranges itself on the way.
    var hasFans: Bool { fanCount > 0 }
    /// System readings keep coming: without them, the menu bar must not show an old throttling state.
    var isSamplingSystem: Bool { systemTask != nil }

    /// Saved setting, on by default. Processes are still read only for the open panel.
    var backgroundRefreshEnabled: Bool {
        didSet {
            guard backgroundRefreshEnabled != oldValue else { return }
            defaults.set(backgroundRefreshEnabled, forKey: Self.backgroundRefreshKey)
            if !isShowingSystemUI {
                restartSystemSampling(refreshImmediately: backgroundRefreshEnabled)
            }
        }
    }

    /// How the CPU/GPU tiles count: out of 100%, or summed over the cores. Does not change the readings.
    var percentScale: PercentScale {
        didSet { defaults.set(percentScale.rawValue, forKey: Self.percentScaleKey) }
    }

    /// What the status item shows. Every style but the icon keeps the system readings going every 2 s
    /// while the panel is closed.
    var menuBarStyle: MenuBarStyle {
        didSet {
            guard menuBarStyle != oldValue else { return }
            defaults.set(menuBarStyle.rawValue, forKey: Self.menuBarStyleKey)
            onSystemReading?()
            if !isShowingSystemUI {
                restartSystemSampling(refreshImmediately: true)
            }
        }
    }

    /// Called on the main thread after each system reading, panel open or closed, and when the menu bar
    /// style changes: the status item redraws itself from it.
    @ObservationIgnored var onSystemReading: (@MainActor () -> Void)?

    var panelVisible = false {
        didSet {
            guard panelVisible != oldValue else { return }
            // Readings taken while the panel was closed show up at once when it opens.
            if panelVisible { withMutation(keyPath: \.readings) {} }
            restartSystemSampling(refreshImmediately: panelVisible)
            updateProcessSampling(restart: panelVisible)
        }
    }

    var historyWindowVisible = false {
        didSet {
            guard historyWindowVisible != oldValue else { return }
            // Keep the closed panel dormant: History observes only `historyRevision`.
            if historyWindowVisible { historyRevision &+= 1 }
            restartSystemSampling(refreshImmediately: historyWindowVisible)
        }
    }

    var processWindowVisible = false {
        didSet {
            guard processWindowVisible != oldValue else { return }
            if !processWindowVisible {
                processGroups = []
                processTrends = [:]
            }
            updateProcessSampling(restart: false)
        }
    }

    var topCPUApp: AppUsage? {
        apps.max { $0.cpu < $1.cpu }
    }

    private var isShowingSystemUI: Bool { panelVisible || historyWindowVisible }

    private let sampler: Sampler
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var systemTask: Task<Void, Never>?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundAppsCache: (pids: Set<pid_t>, at: TimeInterval)?
    @ObservationIgnored private var systemNeedsPriming = true
    @ObservationIgnored private var stopped = false

    init(
        defaults: UserDefaults = .standard,
        chip: ChipInfo = .current,
        fanCount: Int = FanSampler.count(),
        historyURL: URL? = nil
    ) {
        self.defaults = defaults
        self.chip = chip
        self.fanCount = fanCount
        // Persist history only for the real bundled app with standard defaults, or an explicit URL.
        let resolvedHistoryURL = historyURL ?? (defaults === UserDefaults.standard ? HistoryStore.defaultStorageURL : nil)
        historyStore = HistoryStore(storageURL: resolvedHistoryURL)
        sampler = Sampler(fanless: fanCount == 0)
        backgroundRefreshEnabled = defaults.object(forKey: Self.backgroundRefreshKey) as? Bool ?? true
        percentScale = defaults.string(forKey: Self.percentScaleKey).flatMap(PercentScale.init) ?? .total
        menuBarStyle = defaults.string(forKey: Self.menuBarStyleKey).flatMap(MenuBarStyle.init) ?? .icon
        restartSystemSampling(refreshImmediately: true)
    }

    deinit {
        systemTask?.cancel()
        processTask?.cancel()
    }

    func stop() {
        stopped = true
        systemTask?.cancel()
        processTask?.cancel()
        systemTask = nil
        processTask = nil
        historyStore.flushSynchronously()
    }

    func flushHistory() {
        historyStore.flushSynchronously()
    }

    func clearHistory() {
        historyStore.clear()
        historyRevision &+= 1
    }

    private func restartSystemSampling(refreshImmediately: Bool) {
        systemTask?.cancel()
        systemTask = nil
        guard !stopped else { return }
        let activeUI = isShowingSystemUI
        let liveMenuBar = menuBarStyle.showsReadings
        guard activeUI || backgroundRefreshEnabled || liveMenuBar else {
            // The next CPU measurement must leave out the period without readings.
            systemNeedsPriming = true
            // The status item drops what it can no longer keep up to date (throttling mark).
            onSystemReading?()
            return
        }
        let interval = activeUI ? Self.visibleInterval : liveMenuBar ? Self.menuBarInterval : Self.backgroundInterval
        // Panel & History closed, clocks and temperatures show nowhere on a Mac with fans (the menu bar
        // shows usage only): read at the background pace, so opening shows values at most 10 s old.
        // Without fans, the throttling mark needs them at every reading.
        let sensorInterval: Duration? = activeUI || !hasFans ? nil : Self.backgroundInterval
        // Background: lower priority, and wake-ups macOS can coalesce.
        let tolerance: Duration? = activeUI ? nil : liveMenuBar ? .milliseconds(500) : .seconds(1)
        let needsPriming = systemNeedsPriming || !hasSample
        systemTask = Task(priority: activeUI ? nil : .utility) { [weak self, sampler] in
            do {
                if needsPriming {
                    try await sampler.primeCPU()
                    try Task.checkCancellation()
                    self?.systemNeedsPriming = false
                    try await Task.sleep(for: .milliseconds(600))
                } else if !refreshImmediately {
                    try await Task.sleep(for: interval, tolerance: tolerance)
                }
                while !Task.isCancelled {
                    let snapshot = try await sampler.sampleSystem(sensorInterval: sensorInterval)
                    try Task.checkCancellation()
                    self?.apply(snapshot)
                    try await Task.sleep(for: interval, tolerance: tolerance)
                }
            } catch is CancellationError {
                // Change of pace, refresh turned off, or the app quitting.
            } catch {
                assertionFailure("Sampling failed: \(error)")
            }
        }
    }

    private func reading<Value>(_ keyPath: KeyPath<Readings, Value>) -> Value {
        access(keyPath: \.readings)
        return readings[keyPath: keyPath]
    }

    /// Panel closed, no view shows the readings: keep them without notifying the views.
    private func updateReadings(_ change: (inout Readings) -> Void) {
        guard panelVisible else { return change(&readings) }
        withMutation(keyPath: \.readings) { change(&readings) }
    }

    private func apply(_ snapshot: SystemSnapshot) {
        let hasFans = self.hasFans
        let now = Date.now.timeIntervalSince1970
        updateReadings { readings in
            readings.cpu = snapshot.cpu
            readings.memory = snapshot.memory
            readings.gpu = snapshot.gpu
            readings.temperatures = snapshot.temperatures
            readings.lowPowerModeEnabled = snapshot.lowPowerModeEnabled
            readings.frequencies = snapshot.frequencies
            readings.storage = snapshot.storage
            readings.fans = snapshot.fans
            readings.throttling = snapshot.throttling
            readings.hasSample = true
            Self.push(snapshot.cpu.total, into: &readings.cpuHistory)
            Self.push(snapshot.memory.fraction, into: &readings.memoryHistory)
            Self.push(snapshot.gpu ?? 0, into: &readings.gpuHistory)
            if hasFans {
                Self.push(FanReading.averageFraction(snapshot.fans) ?? 0, into: &readings.fanHistory)
            }
            readings.uptime = ProcessInfo.processInfo.systemUptime
        }
        historyStore.record(HistoryPoint.from(snapshot, at: now))
        if historyWindowVisible {
            historyRevision &+= 1
        }
        onSystemReading?()
    }

    /// Processes are read only for the open panel or the Processes window.
    /// `restart`: start again from an empty reading, as each time the panel opens.
    private func updateProcessSampling(restart: Bool) {
        let wanted = (panelVisible || processWindowVisible) && !stopped
        guard restart || wanted != (processTask != nil) else { return }
        processTask?.cancel()
        processTask = nil
        guard wanted else { return }
        updateReadings { readings in
            readings.apps = []
            readings.simulators = nil
            readings.uptime = ProcessInfo.processInfo.systemUptime
        }
        processTask = Task { [weak self, sampler] in
            do {
                try await sampler.primeProcesses()
                try await Task.sleep(for: .milliseconds(600))
                while !Task.isCancelled {
                    let detailed = self?.processWindowVisible ?? false
                    // AppKit knows which apps have an icon in the Dock; read on the main thread.
                    let foregroundApps = detailed ? self?.foregroundApps() ?? [] : []
                    let snapshot = try await sampler.sampleProcesses(detailed: detailed, foregroundApps: foregroundApps)
                    try Task.checkCancellation()
                    self?.applyProcesses(snapshot)
                    try await Task.sleep(for: Self.visibleInterval)
                }
            } catch is CancellationError {
                // Panel and window closed: also cut the priming delay short.
            } catch {
                assertionFailure("Sampling failed: \(error)")
            }
        }
    }

    /// Reading AppKit's list costs ~20 ms on the main thread: read at most every 10 s.
    private func foregroundApps() -> Set<pid_t> {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = foregroundAppsCache, now - cached.at < 10 { return cached.pids }
        let pids = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        foregroundAppsCache = (pids, now)
        return pids
    }

    private func applyProcesses(_ snapshot: ProcessesSnapshot) {
        updateReadings { readings in
            readings.apps = snapshot.apps
            readings.simulators = snapshot.simulators
        }
        // A simulator stays "shutting down" until its launchd_sim is gone. Assigned only on a change: the panel
        // reads these, and the Processes window alone must not wake it every 2 s (Docs/Performance.md).
        let running = Set(snapshot.simulators.map(\.id))
        if !simulatorsShuttingDown.isSubset(of: running) {
            simulatorsShuttingDown.formIntersection(running)
        }
        if simulatorErrors.keys.contains(where: { !running.contains($0) }) {
            simulatorErrors = simulatorErrors.filter { running.contains($0.key) }
        }
        guard processWindowVisible, let groups = snapshot.groups else { return }
        processGroups = groups
        var trends: [String: ProcessTrend] = [:]
        trends.reserveCapacity(groups.count)
        for group in groups {
            var trend = processTrends[group.id] ?? ProcessTrend()
            trend.record(cpu: group.cpu, gpu: group.gpu, memory: group.memory)
            trends[group.id] = trend
        }
        processTrends = trends
    }

    func shutDown(_ targets: [SimulatorUsage]) {
        let targets = targets.filter { !simulatorsShuttingDown.contains($0.id) }
        guard !targets.isEmpty else { return }
        for target in targets { simulatorErrors[target.id] = nil }
        simulatorsShuttingDown.formUnion(targets.map(\.id))
        for target in targets {
            Task { [weak self] in
                guard let failure = await SimulatorControl.shutDown(target) else { return }
                self?.simulatorsShuttingDown.remove(target.id)
                self?.simulatorErrors[target.id] = failure
            }
        }
    }

    private static func push(_ value: Double, into history: inout [Double]) {
        history.append(value)
        if history.count > historyLength {
            history.removeFirst(history.count - historyLength)
        }
    }
}

enum PercentScale: String, CaseIterable, Sendable {
    /// 100% = the whole chip busy.
    case total
    /// 100% per core, as Activity Monitor shows CPU: 1,800% on 18 cores.
    case perCore

    /// Factor applied to a 0...1 rate; 1 when the core count is unknown.
    func factor(cores: Int?) -> Int {
        guard self == .perCore, let cores, cores > 0 else { return 1 }
        return cores
    }

    /// Converts a per-process CPU percentage (stored in % of one core) to the selected scale.
    func processCPU(_ perCorePercent: Double, cores: Int) -> Double {
        guard self == .total, cores > 0 else { return perCorePercent }
        return perCorePercent / Double(cores)
    }

    /// Converts a per-process GPU percentage (stored in % of total GPU time, 0...100) to the selected scale.
    func processGPU(_ totalPercent: Double, cores: Int?) -> Double {
        guard self == .perCore, let cores, cores > 0 else { return totalPercent }
        return totalPercent * Double(cores)
    }
}

struct ProcessTrend: Sendable {
    /// Two minutes at the 2 s pace, like the panel's curves.
    static let length = 60

    private(set) var cpu: [Double] = []
    private(set) var gpu: [Double] = []
    private(set) var memory: [UInt64] = []

    mutating func record(cpu value: Double, gpu gpuValue: Double = 0, memory bytes: UInt64) {
        cpu.append(value)
        gpu.append(gpuValue)
        memory.append(bytes)
        if cpu.count > Self.length {
            cpu.removeFirst(cpu.count - Self.length)
            gpu.removeFirst(gpu.count - Self.length)
            memory.removeFirst(memory.count - Self.length)
        }
    }
}

#if DEMO_DATA
/// Made-up readings for the README screenshots. Never built into the app: only a harness compiled with
/// `-D DEMO_DATA` calls this, so no screenshot shows a real user's apps, processes or paths.
extension SystemMonitor {
    struct Demo {
        var system: SystemSnapshot
        var cpuHistory: [Double]
        var memoryHistory: [Double]
        var gpuHistory: [Double]
        var fanHistory: [Double]
        var apps: [AppUsage]
        var simulators: [SimulatorUsage]
        var groups: [ProcessGroup]
        var trends: [String: ProcessTrend]
        var uptime: TimeInterval
    }

    /// Stops every reading, then shows `demo` as if it had just been read.
    func show(_ demo: Demo) {
        stop()
        apply(demo.system)
        withMutation(keyPath: \.readings) {
            readings.cpuHistory = demo.cpuHistory
            readings.memoryHistory = demo.memoryHistory
            readings.gpuHistory = demo.gpuHistory
            readings.fanHistory = demo.fanHistory
            readings.apps = demo.apps
            readings.simulators = demo.simulators
            readings.uptime = demo.uptime
        }
        processGroups = demo.groups
        processTrends = demo.trends
        onSystemReading?()
    }
}
#endif
