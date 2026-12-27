import Foundation
import Observation

/// Standalone check with the real samplers, without starting the interface.
@main
struct MonitorLifecycleChecks {
    @MainActor
    static func main() async throws {
        let suiteName = "app.matis.siliscope.monitor-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let monitor = SystemMonitor(defaults: defaults)
        defer {
            monitor.stop()
            defaults.removePersistentDomain(forName: suiteName)
        }
        precondition(monitor.backgroundRefreshEnabled, "Background refresh on by default")
        precondition(monitor.percentScale == .total, "Percentages out of 100% by default")
        precondition(PercentScale.total.factor(cores: 18) == 1 && PercentScale.perCore.factor(cores: 18) == 18)
        precondition(PercentScale.perCore.factor(cores: nil) == 1, "GPU without a core count: stay out of 100%")
        precondition(PercentScale.total.processCPU(900, cores: 18) == 50 && PercentScale.perCore.processCPU(900, cores: 18) == 900)
        precondition(PercentScale.total.processGPU(31, cores: 20) == 31 && PercentScale.perCore.processGPU(31, cores: 20) == 620)
        precondition(PercentScale.perCore.processGPU(31, cores: nil) == 31, "GPU without core count stays out of 100%")
        // Without a localized bundle, the formats are the English ones.
        precondition(Fmt.percent(0.5) == "50%" && Fmt.percent(0.5, scale: 18) == "900%")
        precondition(Fmt.percent(1, scale: 18) == "1,800%", Fmt.percent(1, scale: 18))
        precondition(Fmt.uptime(3 * 86_400 + 4 * 3_600 + 60) == "3d 4h" && Fmt.uptime(7_500) == "2h 5m" && Fmt.uptime(240) == "4 min")
        precondition(Fmt.bytes(3 << 30) == "3.0 GB" && Fmt.bytes(512 << 20) == "512 MB" && Fmt.wholeGigabytes(48 << 30) == "48 GB")
        precondition(Fmt.frequency(3630, of: 4608) == "3.63 / 4.61 GHz")
        monitor.percentScale = .perCore
        precondition(SystemMonitor(defaults: defaults).percentScale == .perCore, "Scale choice saved")
        monitor.percentScale = .total
        try await waitUntil { monitor.hasSample }
        if CommandLine.arguments.contains("--require-clocks") {
            precondition(monitor.chip.clusters.indices.allSatisfy { monitor.frequencies.cluster($0).activity != nil }
                         && monitor.frequencies.gpu.activity != nil, "Frequencies of each group included in the native readings")
        }
        // Storage read with the rest of the system, in decimal units as in Finder.
        guard let storage = monitor.storage else { preconditionFailure("Startup disk storage read") }
        precondition(storage.total > 0 && storage.used <= storage.total && storage.available <= storage.total)
        precondition(Fmt.storage(494_000_000_000) == "494 GB" && Fmt.storage(1_200_000_000_000) == "1.2 TB")
        print("Real storage: \(Fmt.storage(storage.used)) of \(Fmt.storage(storage.total)), \(Fmt.storage(storage.available)) free, swap \(Fmt.bytes(monitor.memory.swapUsed))")
        let firstHistory = monitor.cpuHistory
        let observed = Flag()
        withObservationTracking {
            _ = (monitor.cpuHistory, monitor.temperatures, monitor.hasSample, monitor.uptime)
        } onChange: { observed.fired = true }
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.cpuHistory == firstHistory, "No 2 s pace while the panel is closed")
        try await Task.sleep(for: .seconds(8))
        // The 10 s tick can be late by the cost of the reading and the tolerance of macOS timers.
        try await waitUntil { monitor.cpuHistory.count > firstHistory.count }
        precondition(monitor.cpuHistory.count == firstHistory.count + 1, "Background reading every 10 s")
        precondition(monitor.apps.isEmpty, "No process reading in the background")
        precondition(!observed.fired, "Panel closed: reading kept without waking the views")
        print("OK: on by default, 10 s pace while closed, processes idle.")

        let history = monitor.cpuHistory
        monitor.panelVisible = true
        precondition(observed.fired, "Opening: the views get the background readings at once")
        precondition(monitor.hasSample && monitor.cpuHistory == history, "Data and graph available as soon as the panel opens")
        try await waitUntil { monitor.cpuHistory.count > history.count }
        precondition(Array(monitor.cpuHistory.prefix(history.count)) == history, "History kept on opening")
        let openCount = monitor.cpuHistory.count
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.cpuHistory.count > openCount, "2 s pace while the panel is open")

        monitor.backgroundRefreshEnabled = false
        let enabledCount = monitor.cpuHistory.count
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.cpuHistory.count > enabledCount, "The setting does not pause the open panel's readings")
        monitor.panelVisible = false
        let pausedHistory = monitor.cpuHistory
        let pausedUptime = monitor.uptime
        let pausedApps = monitor.apps.map(\.cpu)
        try await Task.sleep(for: .milliseconds(10500))
        precondition(monitor.cpuHistory == pausedHistory && monitor.uptime == pausedUptime, "No reading while closed when the setting is off")
        precondition(monitor.apps.map(\.cpu) == pausedApps, "Processes paused on closing")
        print("OK: refresh on opening, history kept, turning off works.")

        let restored = SystemMonitor(defaults: defaults)
        defer { restored.stop() }
        precondition(!restored.backgroundRefreshEnabled, "Setting turned off, restored at the next launch")
        try await Task.sleep(for: .milliseconds(800))
        precondition(!restored.hasSample, "No reading at launch when the setting is off")
        restored.stop()

        monitor.panelVisible = true
        precondition(monitor.hasSample && monitor.cpuHistory == pausedHistory, "Cache kept even without background readings")
        try await Task.sleep(for: .milliseconds(100))
        monitor.panelVisible = false
        try await Task.sleep(for: .milliseconds(800))
        precondition(monitor.cpuHistory == pausedHistory, "Cancelled while the CPU counters were priming")
        monitor.panelVisible = true
        monitor.panelVisible = false
        monitor.panelVisible = true
        try await waitUntil { monitor.cpuHistory.count > pausedHistory.count }
        precondition(monitor.cpuHistory.count == pausedHistory.count + 1, "A single loop after a quick reopening")
        precondition(monitor.frequencies.interval.map { $0 < 3 } ?? true, "The frequency after resuming leaves out the pause")

        monitor.panelVisible = false
        monitor.backgroundRefreshEnabled = true
        let resumedCount = monitor.cpuHistory.count
        try await waitUntil { monitor.cpuHistory.count > resumedCount }
        let resumedHistory = monitor.cpuHistory
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.cpuHistory == resumedHistory, "Turned on again at the 10 s pace")
        let reloaded = SystemMonitor(defaults: defaults)
        defer { reloaded.stop() }
        precondition(reloaded.backgroundRefreshEnabled, "Setting turned on again, restored at the next launch")
        reloaded.stop()

        // Live menu bar readings: every 2 s with the panel closed, even with the background refresh off.
        monitor.backgroundRefreshEnabled = false
        let statusItem = Flag()
        monitor.onSystemReading = { statusItem.fired = true }
        monitor.menuBarStyle = .cpu
        let saved = SystemMonitor(defaults: defaults)
        saved.stop()
        precondition(saved.menuBarStyle == .cpu, "Menu bar style saved")
        let liveCount = monitor.cpuHistory.count
        try await waitUntil { monitor.cpuHistory.count > liveCount }
        let liveNext = monitor.cpuHistory.count
        try await Task.sleep(for: .milliseconds(2700))
        precondition(monitor.cpuHistory.count > liveNext, "Menu bar readings every 2 s while the panel is closed")
        precondition(statusItem.fired, "The status item hears about each reading")
        // The menu bar shows usage only: on a Mac with fans, the clocks and temperatures are read at the
        // 10 s pace, the readings in between repeat them. Three readings in a row hold at most one new one.
        var intervals: Set<Double> = []
        for _ in 0..<3 {
            let count = monitor.cpuHistory.count
            try await waitUntil { monitor.cpuHistory.count > count }
            intervals.insert(monitor.frequencies.interval ?? -1)
        }
        precondition(!monitor.hasFans || intervals.count <= 2, "Panel closed: clocks read at the 10 s pace only")
        monitor.menuBarStyle = .icon
        let iconHistory = monitor.cpuHistory
        try await Task.sleep(for: .milliseconds(2700))
        precondition(monitor.cpuHistory == iconHistory, "Icon only, refresh off: no reading while closed")
        print("OK: live menu bar readings every 2 s, clocks and temperatures every 10 s, none for the icon alone.")
        monitor.stop()
        let stoppedHistory = monitor.cpuHistory
        try await Task.sleep(for: .milliseconds(800))
        precondition(monitor.cpuHistory == stoppedHistory, "Explicit stop of every task")
        print("OK: setting saved, cancellation, reopening and turning on again.")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(condition(), "Reading expected within 3 s, without waiting for the next 10 s tick")
    }
}

private final class Flag: @unchecked Sendable {
    var fired = false
}
