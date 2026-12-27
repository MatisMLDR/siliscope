import Foundation
import IOKit

/// Owned by the Sampler actor only. Caches the `IOAccelerator` service handles instead of running
/// a kernel registry match on every reading.
final class GPUSampler {
    private let performanceStatisticsKey = "PerformanceStatistics" as CFString

    private var services: [io_service_t] = []

    deinit {
        releaseServices()
    }

    /// Overall GPU utilization (0...1), or nil when the driver does not expose it.
    func sample() -> Double? {
        if services.isEmpty { discoverServices() }
        if let value = readUtilization() { return value }
        // Driver reset or hot-unplug: rediscover once before giving up.
        releaseServices()
        discoverServices()
        return readUtilization()
    }

    /// One-shot convenience read without keeping handles open.
    static func sample() -> Double? {
        GPUSampler().sample()
    }

    private func readUtilization() -> Double? {
        var utilization: Double?
        for service in services {
            guard let stats = IORegistryEntryCreateCFProperty(service, performanceStatisticsKey, nil, 0)?
                .takeRetainedValue() as? [String: Any],
                let percent = stats["Device Utilization %"] as? NSNumber
            else { continue }
            utilization = max(utilization ?? 0, min(percent.doubleValue / 100, 1))
        }
        return utilization
    }

    private func discoverServices() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            services.append(service)
        }
    }

    private func releaseServices() {
        for service in services { IOObjectRelease(service) }
        services.removeAll(keepingCapacity: true)
    }
}

/// Per-process GPU time deltas read from `IOAccelerator` child `IOUserClient` entries (`AppUsage`).
/// Called only while the panel or Processes window is open; zero background cost.
final class ProcessGPUSampler {
    private let appUsageKey = "AppUsage" as CFString
    private let creatorKey = "IOUserClientCreator" as CFString

    private var services: [io_service_t] = []
    private var previousTimes: [UInt64: UInt64] = [:]
    private var clientPIDs: [UInt64: pid_t] = [:]
    private var previousStamp: UInt64 = 0

    deinit {
        releaseServices()
    }

    func reset() {
        previousTimes.removeAll(keepingCapacity: true)
        clientPIDs.removeAll(keepingCapacity: true)
        previousStamp = 0
    }

    /// GPU utilization per PID (in % of wall-clock GPU time, as Activity Monitor counts it).
    /// The first call after `reset()` only primes the counters and returns an empty map.
    func sample() -> [pid_t: Double] {
        let stamp = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousStamp == 0 ? 0 : Double(stamp - previousStamp)
        if services.isEmpty { discoverServices() }

        var currentTimes: [UInt64: UInt64] = [:]
        currentTimes.reserveCapacity(previousTimes.count)
        var nextClientPIDs: [UInt64: pid_t] = [:]
        nextClientPIDs.reserveCapacity(clientPIDs.count)
        var pidDeltas: [pid_t: UInt64] = [:]
        var foundAnyChild = false

        for service in services {
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }

            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                foundAnyChild = true

                // Skip idle user clients before asking IOKit for their creator string or entry ID.
                guard let appUsage = IORegistryEntryCreateCFProperty(child, appUsageKey, nil, 0)?
                    .takeRetainedValue() as? [[String: Any]],
                    !appUsage.isEmpty
                else { continue }

                var total: UInt64 = 0
                for entry in appUsage {
                    if let ns = (entry["accumulatedGPUTime"] as? NSNumber)?.int64Value, ns > 0 {
                        total &+= UInt64(ns)
                    }
                }
                guard total > 0 else { continue }

                var entryID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(child, &entryID) == KERN_SUCCESS else { continue }
                currentTimes[entryID] = total

                let pid: pid_t
                if let cached = clientPIDs[entryID] {
                    pid = cached
                } else if let creator = IORegistryEntryCreateCFProperty(child, creatorKey, nil, 0)?
                    .takeRetainedValue() as? String,
                    let parsed = Self.creatorPID(from: creator) {
                    pid = parsed
                } else {
                    continue
                }
                nextClientPIDs[entryID] = pid

                guard elapsed > 0 else { continue }
                let delta: UInt64
                if let before = previousTimes[entryID] {
                    delta = total >= before ? total - before : 0
                } else {
                    // Brand-new client or first Metal submission since the previous reading:
                    // cap against impossible jumps if an existing handle was somehow missed.
                    let sanityLimit = UInt64(elapsed * 16)
                    delta = total <= sanityLimit ? total : 0
                }
                if delta > 0 {
                    pidDeltas[pid, default: 0] &+= delta
                }
            }
        }

        if !foundAnyChild && !services.isEmpty {
            releaseServices()
        }

        previousTimes = currentTimes
        clientPIDs = nextClientPIDs
        previousStamp = stamp

        guard elapsed > 0, !pidDeltas.isEmpty else { return [:] }
        var result: [pid_t: Double] = [:]
        result.reserveCapacity(pidDeltas.count)
        for (pid, delta) in pidDeltas {
            result[pid] = Double(delta) / elapsed * 100
        }
        return result
    }

    /// Parses `"pid 613, WindowServer"` → `613`.
    static func creatorPID(from creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let rest = creator.dropFirst(4)
        let end = rest.firstIndex(of: ",") ?? rest.endIndex
        guard let pid = pid_t(rest[..<end]), pid > 0 else { return nil }
        return pid
    }

    private func discoverServices() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            services.append(service)
        }
    }

    private func releaseServices() {
        for service in services { IOObjectRelease(service) }
        services.removeAll(keepingCapacity: true)
    }
}
