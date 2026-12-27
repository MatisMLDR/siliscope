import Foundation
import Observation

/// Standalone check: multi-tier HistoryStore, binary persistence, downsampling, gap handling,
/// per-process GPU parsing, MenuBarRenderer caching and History window lifecycle isolation.
@main
struct HistoryChecks {
    @MainActor
    static func main() async throws {
        checkPointBinaryRoundtrip()
        checkTiersAndFallback()
        checkDownsamplingAndGaps()
        checkDiskPersistence()
        checkDeltaFormatting()
        checkProcessGPUParsing()
        try await checkHistoryWindowIsolation()
        print("OK: all History, GPU process and optimization checks passed.")
    }

    static func checkPointBinaryRoundtrip() {
        let point = HistoryPoint(
            timestamp: 1_798_390_000.5,
            cpu: 0.42, cpuPeak: 0.88, cpuUser: 0.31, cpuSystem: 0.11,
            memoryFraction: 0.62, memoryUsedGB: 29.75, memoryTotalGB: 48.0, swapUsedGB: 1.25,
            gpu: 0.19, gpuPeak: 0.74,
            fanFraction: 0.35, fanRPM: 2410,
            storageFraction: 0.58, storageUsedGB: 582.4, storageTotalGB: 995.0,
            cpuTemp: 64.5, gpuTemp: 51.2
        )
        var data = Data()
        point.encode(into: &data)
        precondition(data.count == HistoryPoint.encodedSize)
        let decoded = data.withUnsafeBytes { HistoryPoint.decode(from: $0, at: 0) }
        precondition(decoded == point, "Binary roundtrip preserves every field exactly")

        // Unavailable fields encoded as NaN roundtrip cleanly to nil accessors.
        let sparse = HistoryPoint(
            timestamp: 1_798_390_010,
            cpu: 0.1, cpuPeak: 0.1, cpuUser: 0.08, cpuSystem: 0.02,
            memoryFraction: 0.5, memoryUsedGB: 8, memoryTotalGB: 16, swapUsedGB: 0,
            gpu: .nan, gpuPeak: .nan,
            fanFraction: .nan, fanRPM: .nan,
            storageFraction: .nan, storageUsedGB: .nan, storageTotalGB: .nan,
            cpuTemp: .nan, gpuTemp: .nan
        )
        var sparseData = Data()
        sparse.encode(into: &sparseData)
        let sparseDecoded = sparseData.withUnsafeBytes { HistoryPoint.decode(from: $0, at: 0) }
        precondition(sparseDecoded == sparse)
        precondition(sparseDecoded.gpuValue == nil && sparseDecoded.fanRPMValue == nil && sparseDecoded.storageUsedBytes == nil)
        precondition(sparseDecoded.cpuTempValue == nil && sparseDecoded.gpuTempValue == nil)
        print("OK: HistoryPoint binary encoding and NaN roundtrip.")
    }

    @MainActor
    static func checkTiersAndFallback() {
        let store = HistoryStore(storageURL: nil, now: 0)
        // Record 10 minutes of 10 s samples (60 points).
        let base: TimeInterval = 1_700_000_000
        for i in 0..<60 {
            let t = base + Double(i * 10)
            let cpu: Float = i == 25 ? 0.95 : 0.20
            store.record(makePoint(at: t, cpu: cpu, gpu: i == 25 ? 0.80 : 0.10, storageGB: 500 + Float(i) * 0.1))
        }
        let now = base + 590
        let fifteen = store.points(for: .fifteenMinutes, now: now)
        precondition(fifteen.count == 60, "All 60 fine points in 15 min window")
        // When total history fits inside 1 hour, coarser views keep fine resolution.
        let six = store.points(for: .sixHours, now: now)
        precondition(six.count == 60, "6h falls back to fine tier when all data is < 1h old")

        // Now advance across 2.5 hours (150 minutes) with 2 samples per minute to populate minute tier.
        let store2 = HistoryStore(storageURL: nil, now: 0)
        for minute in 0..<150 {
            let slot = base + Double(minute * 60)
            let peak: Float = minute == 40 ? 0.92 : 0.30
            store2.record(makePoint(at: slot + 5, cpu: 0.20, gpu: 0.10, storageGB: 500))
            store2.record(makePoint(at: slot + 35, cpu: peak, gpu: peak * 0.5, storageGB: 500 + Float(minute) * 0.05))
        }
        let end = base + 150 * 60
        let hourPoints = store2.points(for: .oneHour, now: end)
        let sixPoints = store2.points(for: .sixHours, now: end)
        precondition(hourPoints.count <= 122 && hourPoints.count >= 115, "1h uses fine tier (\(hourPoints.count))")
        precondition(sixPoints.count == 150, "6h uses minute tier (\(sixPoints.count))")
        // Peak from minute 40 is preserved in the minute bucket even though average is (0.20 + 0.92)/2 = 0.56.
        let peakBucket = sixPoints[40]
        precondition(abs(peakBucket.cpu - 0.56) < 0.01 && abs(peakBucket.cpuPeak - 0.92) < 0.01,
                     "Minute bucket preserves both mean (\(peakBucket.cpu)) and peak (\(peakBucket.cpuPeak))")

        // Verify strict upper bounds on RAM across 10 simulated days.
        let longStore = HistoryStore(storageURL: nil, now: 0)
        for step in 0..<(10 * 24 * 4) { // 10 days, 1 sample every 15 min
            longStore.record(makePoint(at: base + Double(step * 900), cpu: 0.25, gpu: 0.15, storageGB: 600))
        }
        let weekEnd = base + Double(10 * 24 * 4 * 900)
        let weekPoints = longStore.points(for: .sevenDays, now: weekEnd)
        precondition(weekPoints.count <= HistoryStore.quarterHourLimit + 1, "7d tier bounded at 672 buckets")
        precondition(longStore.totalStoredPoints <= HistoryStore.fineLimit + HistoryStore.minuteLimit + HistoryStore.quarterHourLimit + 3)
        print("OK: 3-tier accumulation, peak preservation, smart fallback and memory bounds.")
    }

    static func checkDownsamplingAndGaps() {
        let base: TimeInterval = 1_700_000_000
        var points: [HistoryPoint] = []
        // Segment 1: 300 points at 2 s pace (10 min), then a 10-minute sleep gap, then Segment 2: 300 points.
        for i in 0..<300 {
            points.append(makePoint(at: base + Double(i * 2), cpu: i == 150 ? 0.99 : 0.15, gpu: 0.1, storageGB: 500))
        }
        let seg2Start = base + 1200 // 600 s gap after seg1 end (base + 598)
        for i in 0..<300 {
            points.append(makePoint(at: seg2Start + Double(i * 2), cpu: 0.25, gpu: 0.2, storageGB: 500))
        }
        let reduced = HistoryStore.downsample(points, maxPoints: 100, gapThreshold: 35)
        precondition(reduced.count <= 110 && reduced.count >= 60, "Downsampled count near budget: \(reduced.count)")
        // The 600 s sleep gap must still be present as a gap > 35 s between consecutive points.
        let gapCount = zip(reduced, reduced.dropFirst()).filter { $1.timestamp - $0.timestamp > 35 }.count
        precondition(gapCount == 1, "Downsampling preserves sleep gap without bridging it")
        precondition(reduced.contains { $0.cpuPeak >= 0.98 }, "Peak preserved through downsampling")
        print("OK: downsampling caps vertices while preserving spikes and sleep gaps.")
    }

    @MainActor
    static func checkDiskPersistence() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("siliscope-history-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("history.bin")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date.now.timeIntervalSince1970
        let store = HistoryStore(storageURL: file, now: now)
        for i in 0..<20 {
            store.record(makePoint(at: now - Double((20 - i) * 10), cpu: Float(i) / 40, gpu: 0.3, storageGB: 512))
        }
        store.flushSynchronously()
        precondition(FileManager.default.fileExists(atPath: file.path), "Binary history file written")

        let reloaded = HistoryStore(storageURL: file, now: now)
        let loaded = reloaded.points(for: .fifteenMinutes, now: now)
        precondition(loaded.count == 20, "Reloaded exact 20 fine points (got \(loaded.count))")
        precondition(abs(loaded.last!.cpu - 19.0 / 40.0) < 0.001)

        // Corrupt file is ignored cleanly without crashing.
        try! Data([0x00, 0x01, 0x02, 0x03]).write(to: file)
        let corrupt = HistoryStore(storageURL: file, now: now)
        precondition(corrupt.totalStoredPoints == 0)

        reloaded.clear()
        precondition(reloaded.totalStoredPoints == 0 && !FileManager.default.fileExists(atPath: file.path), "Clear removes disk file")
        print("OK: compact binary disk persistence, reload, corruption safety and clear.")
    }

    static func checkDeltaFormatting() {
        precondition(Fmt.signedStorageDelta(0) == "0 MB")
        precondition(Fmt.signedStorageDelta(1_500_000_000) == "+1.5 GB", Fmt.signedStorageDelta(1_500_000_000))
        precondition(Fmt.signedStorageDelta(-420_000_000) == "−420 MB", Fmt.signedStorageDelta(-420_000_000))
        precondition(Fmt.signedStorageDelta(1_250_000_000_000) == "+1.25 TB", Fmt.signedStorageDelta(1_250_000_000_000))
        print("OK: signed storage delta formatting.")
    }

    static func checkProcessGPUParsing() {
        precondition(ProcessGPUSampler.creatorPID(from: "pid 613, WindowServer") == 613)
        precondition(ProcessGPUSampler.creatorPID(from: "pid 1") == 1)
        precondition(ProcessGPUSampler.creatorPID(from: "pid 0, kernel") == nil)
        precondition(ProcessGPUSampler.creatorPID(from: "WindowServer") == nil)
        precondition(ProcessGPUSampler.creatorPID(from: "pid abc, foo") == nil)

        let sampler = ProcessGPUSampler()
        precondition(sampler.sample().isEmpty, "First call only primes counters")
        usleep(300_000)
        let second = sampler.sample()
        precondition(second.values.allSatisfy { $0.isFinite && $0 >= 0 }, "Live GPU percentages are finite and non-negative")
        print("OK: per-process GPU creator parsing and live IOKit sampling (\(second.count) active GPU PIDs).")
    }

    @MainActor
    static func checkHistoryWindowIsolation() async throws {
        let suite = "app.matis.siliscope.history-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let monitor = SystemMonitor(defaults: defaults)
        defer {
            monitor.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        // Wait for the initial sample in background.
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !monitor.hasSample && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(monitor.hasSample && monitor.historyStore.totalStoredPoints >= 1)
        precondition(monitor.historyRevision == 0, "History closed: revision never incremented")

        // Cache key stays stable for icon-only mode when nothing changes.
        let k1 = MenuBarRenderer.cacheKey(for: monitor)
        let k2 = MenuBarRenderer.cacheKey(for: monitor)
        precondition(k1 == k2, "MenuBarRenderer cache key is stable")

        // Opening the History window wakes ONLY historyRevision, NOT the closed panel, and does NOT run processes.
        let panelWoke = Flag()
        let historyWoke = Flag()
        withObservationTracking {
            _ = (monitor.cpuHistory, monitor.hasSample, monitor.uptime)
        } onChange: { panelWoke.fired = true }
        withObservationTracking {
            _ = monitor.historyRevision
        } onChange: { historyWoke.fired = true }

        monitor.historyWindowVisible = true
        precondition(historyWoke.fired, "Opening History notifies HistoryView immediately")
        precondition(!panelWoke.fired, "Opening History never wakes the closed panel")

        let countBefore = monitor.historyStore.totalStoredPoints
        let revBefore = monitor.historyRevision
        let wait2s = ContinuousClock.now.advanced(by: .seconds(3))
        while monitor.historyRevision == revBefore && ContinuousClock.now < wait2s {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(monitor.historyRevision > revBefore && monitor.historyStore.totalStoredPoints > countBefore,
                     "History window drives 2 s system readings")
        precondition(!panelWoke.fired, "2 s ticks for History window still never wake the closed panel")
        precondition(monitor.apps.isEmpty, "History window never starts ProcessSampler / ps")

        monitor.historyWindowVisible = false
        let closedRev = monitor.historyRevision
        try await Task.sleep(for: .milliseconds(500))
        precondition(monitor.historyRevision == closedRev, "Closing History stops historyRevision updates")
        print("OK: History window lifecycle isolated from panel and process sampling.")
    }

    private static func makePoint(at timestamp: TimeInterval, cpu: Float, gpu: Float, storageGB: Float) -> HistoryPoint {
        HistoryPoint(
            timestamp: timestamp,
            cpu: cpu, cpuPeak: cpu, cpuUser: cpu * 0.7, cpuSystem: cpu * 0.3,
            memoryFraction: 0.5, memoryUsedGB: 24, memoryTotalGB: 48, swapUsedGB: 0.5,
            gpu: gpu, gpuPeak: gpu,
            fanFraction: 0.25, fanRPM: 1800,
            storageFraction: storageGB / 1000, storageUsedGB: storageGB, storageTotalGB: 1000,
            cpuTemp: 60, gpuTemp: 50
        )
    }
}

private final class Flag: @unchecked Sendable {
    var fired = false
}
