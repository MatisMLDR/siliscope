import Foundation

/// Metric families recorded over time and shown in the History window.
enum HistoryMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, gpu, fans, storage

    var id: Self { self }

    var label: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .fans: String(localized: "Fans")
        case .storage: String(localized: "Storage")
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .fans: "fan"
        case .storage: "internaldrive"
        }
    }
}

/// Time windows available in the History window.
enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case fifteenMinutes
    case oneHour
    case sixHours
    case twentyFourHours
    case sevenDays

    var id: Self { self }

    var duration: TimeInterval {
        switch self {
        case .fifteenMinutes: 15 * 60
        case .oneHour: 60 * 60
        case .sixHours: 6 * 60 * 60
        case .twentyFourHours: 24 * 60 * 60
        case .sevenDays: 7 * 24 * 60 * 60
        }
    }

    var label: String {
        switch self {
        case .fifteenMinutes: String(localized: "15 min", comment: "History range")
        case .oneHour: String(localized: "1h", comment: "History range")
        case .sixHours: String(localized: "6h", comment: "History range")
        case .twentyFourHours: String(localized: "24h", comment: "History range")
        case .sevenDays: String(localized: "7d", comment: "History range")
        }
    }

    /// Maximum time between consecutive points before the chart draws a gap (sleep, refresh off).
    var gapThreshold: TimeInterval {
        switch self {
        case .fifteenMinutes: 35
        case .oneHour: 65
        case .sixHours: 5 * 60
        case .twentyFourHours: 10 * 60
        case .sevenDays: 45 * 60
        }
    }
}

/// Compact fixed-size sample (all primitives, zero heap allocations per point).
/// Unavailable values are encoded as `.nan` so optionals add no tag overhead.
struct HistoryPoint: Sendable, Equatable {
    /// Binary wire size per encoded point (1 Double + 17 Floats = 76 bytes).
    static let encodedSize = 76

    var timestamp: Double
    var cpu: Float
    var cpuPeak: Float
    var cpuUser: Float
    var cpuSystem: Float
    var memoryFraction: Float
    /// Binary GiB (matches `Fmt.bytes`).
    var memoryUsedGB: Float
    var memoryTotalGB: Float
    var swapUsedGB: Float
    var gpu: Float
    var gpuPeak: Float
    var fanFraction: Float
    var fanRPM: Float
    var storageFraction: Float
    /// Decimal GB (matches `Fmt.storage` and Finder).
    var storageUsedGB: Float
    var storageTotalGB: Float
    var cpuTemp: Float
    var gpuTemp: Float

    private static let binaryGiB = 1024.0 * 1024.0 * 1024.0
    private static let decimalGB = 1e9

    static func from(_ snapshot: SystemSnapshot, at timestamp: TimeInterval) -> HistoryPoint {
        let fanRPM: Float
        if snapshot.fans.isEmpty {
            fanRPM = .nan
        } else {
            let avg = snapshot.fans.reduce(0.0) { $0 + $1.rpm } / Double(snapshot.fans.count)
            fanRPM = Float(avg)
        }
        let fanFraction = FanReading.averageFraction(snapshot.fans).map(Float.init) ?? .nan
        let gpu = snapshot.gpu.map(Float.init) ?? .nan
        let storageFraction = snapshot.storage.map { Float($0.fraction) } ?? .nan
        let storageUsedGB = snapshot.storage.map { Float(Double($0.used) / decimalGB) } ?? .nan
        let storageTotalGB = snapshot.storage.map { Float(Double($0.total) / decimalGB) } ?? .nan
        return HistoryPoint(
            timestamp: timestamp,
            cpu: Float(snapshot.cpu.total),
            cpuPeak: Float(snapshot.cpu.total),
            cpuUser: Float(snapshot.cpu.user),
            cpuSystem: Float(snapshot.cpu.system),
            memoryFraction: Float(snapshot.memory.fraction),
            memoryUsedGB: Float(Double(snapshot.memory.used) / binaryGiB),
            memoryTotalGB: Float(Double(snapshot.memory.total) / binaryGiB),
            swapUsedGB: Float(Double(snapshot.memory.swapUsed) / binaryGiB),
            gpu: gpu,
            gpuPeak: gpu,
            fanFraction: fanFraction,
            fanRPM: fanRPM,
            storageFraction: storageFraction,
            storageUsedGB: storageUsedGB,
            storageTotalGB: storageTotalGB,
            cpuTemp: snapshot.temperatures.cpu.map(Float.init) ?? .nan,
            gpuTemp: snapshot.temperatures.gpu.map(Float.init) ?? .nan
        )
    }

    var gpuValue: Double? { gpu.isFinite ? Double(gpu) : nil }
    var gpuPeakValue: Double? { gpuPeak.isFinite ? Double(gpuPeak) : nil }
    var fanFractionValue: Double? { fanFraction.isFinite ? Double(fanFraction) : nil }
    var fanRPMValue: Double? { fanRPM.isFinite ? Double(fanRPM) : nil }
    var storageFractionValue: Double? { storageFraction.isFinite ? Double(storageFraction) : nil }
    var storageUsedBytes: UInt64? { storageUsedGB.isFinite ? UInt64(max(0, Double(storageUsedGB) * Self.decimalGB)) : nil }
    var storageTotalBytes: UInt64? { storageTotalGB.isFinite ? UInt64(max(0, Double(storageTotalGB) * Self.decimalGB)) : nil }
    var memoryUsedBytes: UInt64 { UInt64(max(0, Double(memoryUsedGB) * Self.binaryGiB)) }
    var memoryTotalBytes: UInt64 { UInt64(max(0, Double(memoryTotalGB) * Self.binaryGiB)) }
    var swapUsedBytes: UInt64 { UInt64(max(0, Double(swapUsedGB) * Self.binaryGiB)) }
    var cpuTempValue: Double? { cpuTemp.isFinite ? Double(cpuTemp) : nil }
    var gpuTempValue: Double? { gpuTemp.isFinite ? Double(gpuTemp) : nil }

    static func == (lhs: HistoryPoint, rhs: HistoryPoint) -> Bool {
        func same(_ a: Float, _ b: Float) -> Bool { (a.isNaN && b.isNaN) || a == b }
        return lhs.timestamp == rhs.timestamp
            && same(lhs.cpu, rhs.cpu) && same(lhs.cpuPeak, rhs.cpuPeak)
            && same(lhs.cpuUser, rhs.cpuUser) && same(lhs.cpuSystem, rhs.cpuSystem)
            && same(lhs.memoryFraction, rhs.memoryFraction) && same(lhs.memoryUsedGB, rhs.memoryUsedGB)
            && same(lhs.memoryTotalGB, rhs.memoryTotalGB) && same(lhs.swapUsedGB, rhs.swapUsedGB)
            && same(lhs.gpu, rhs.gpu) && same(lhs.gpuPeak, rhs.gpuPeak)
            && same(lhs.fanFraction, rhs.fanFraction) && same(lhs.fanRPM, rhs.fanRPM)
            && same(lhs.storageFraction, rhs.storageFraction) && same(lhs.storageUsedGB, rhs.storageUsedGB)
            && same(lhs.storageTotalGB, rhs.storageTotalGB)
            && same(lhs.cpuTemp, rhs.cpuTemp) && same(lhs.gpuTemp, rhs.gpuTemp)
    }

    // MARK: - Compact little-endian binary encoding

    func encode(into data: inout Data) {
        func append(_ value: Double) {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        func append(_ value: Float) {
            var bits = value.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        append(timestamp)
        append(cpu); append(cpuPeak); append(cpuUser); append(cpuSystem)
        append(memoryFraction); append(memoryUsedGB); append(memoryTotalGB); append(swapUsedGB)
        append(gpu); append(gpuPeak)
        append(fanFraction); append(fanRPM)
        append(storageFraction); append(storageUsedGB); append(storageTotalGB)
        append(cpuTemp); append(gpuTemp)
    }

    static func decode(from bytes: UnsafeRawBufferPointer, at offset: Int) -> HistoryPoint {
        func readDouble(_ delta: Int) -> Double {
            Double(bitPattern: bytes.loadUnaligned(fromByteOffset: offset + delta, as: UInt64.self).littleEndian)
        }
        func readFloat(_ delta: Int) -> Float {
            Float(bitPattern: bytes.loadUnaligned(fromByteOffset: offset + delta, as: UInt32.self).littleEndian)
        }
        return HistoryPoint(
            timestamp: readDouble(0),
            cpu: readFloat(8), cpuPeak: readFloat(12), cpuUser: readFloat(16), cpuSystem: readFloat(20),
            memoryFraction: readFloat(24), memoryUsedGB: readFloat(28), memoryTotalGB: readFloat(32), swapUsedGB: readFloat(36),
            gpu: readFloat(40), gpuPeak: readFloat(44),
            fanFraction: readFloat(48), fanRPM: readFloat(52),
            storageFraction: readFloat(56), storageUsedGB: readFloat(60), storageTotalGB: readFloat(64),
            cpuTemp: readFloat(68), gpuTemp: readFloat(72)
        )
    }
}

/// Three-tier time-series store for CPU, RAM, GPU, Fans and Storage:
/// - Fine: raw readings for 1 hour (capped at 1,800 points ≈ 137 KB)
/// - Minute: 1-minute averages + peaks for 24 hours (capped at 1,440 points ≈ 109 KB)
/// - Quarter-hour: 15-minute averages + peaks for 7 days (capped at 672 points ≈ 51 KB)
///
/// Total memory stays under ~300 KB even after a full week of continuous background sampling.
/// Disk persistence uses a flat binary file flushed at most every 5 minutes (off the main thread),
/// plus on sleep and termination, so normal 2 s / 10 s readings perform zero disk I/O.
@MainActor
final class HistoryStore {
    static let fineRetention: TimeInterval = 60 * 60
    static let minuteRetention: TimeInterval = 24 * 60 * 60
    static let quarterHourRetention: TimeInterval = 7 * 24 * 60 * 60

    static let fineLimit = 1800
    static let minuteLimit = 1440
    static let quarterHourLimit = 672

    private static let minuteBucket: TimeInterval = 60
    private static let quarterHourBucket: TimeInterval = 15 * 60
    private static let flushInterval: TimeInterval = 5 * 60
    private static let fileMagic: UInt32 = 0x53494C49 // "SILI"
    private static let fileVersion: UInt32 = 1

    /// Running O(1) accumulator for a fixed time slot.
    private struct BucketAccumulator {
        var slotStart: Double = 0
        var lastTimestamp: Double = 0
        var count: Int = 0
        var cpuSum: Double = 0
        var cpuPeak: Float = 0
        var cpuUserSum: Double = 0
        var cpuSystemSum: Double = 0
        var memFractionSum: Double = 0
        var memUsedSum: Double = 0
        var memTotalLast: Float = 0
        var swapSum: Double = 0
        var gpuSum: Double = 0
        var gpuPeak: Float = 0
        var gpuCount: Int = 0
        var fanFractionSum: Double = 0
        var fanFractionCount: Int = 0
        var fanRPMSum: Double = 0
        var fanRPMCount: Int = 0
        var storageFractionLast: Float = .nan
        var storageUsedLast: Float = .nan
        var storageTotalLast: Float = .nan
        var cpuTempSum: Double = 0
        var cpuTempCount: Int = 0
        var gpuTempSum: Double = 0
        var gpuTempCount: Int = 0

        mutating func add(_ point: HistoryPoint, slot: Double) {
            if count == 0 {
                slotStart = slot
                cpuPeak = point.cpuPeak
            } else {
                cpuPeak = max(cpuPeak, point.cpuPeak)
            }
            lastTimestamp = point.timestamp
            count += 1
            cpuSum += Double(point.cpu)
            cpuUserSum += Double(point.cpuUser)
            cpuSystemSum += Double(point.cpuSystem)
            memFractionSum += Double(point.memoryFraction)
            memUsedSum += Double(point.memoryUsedGB)
            memTotalLast = point.memoryTotalGB
            swapSum += Double(point.swapUsedGB)
            if point.gpu.isFinite {
                gpuSum += Double(point.gpu)
                gpuPeak = gpuCount == 0 ? point.gpuPeak : max(gpuPeak, point.gpuPeak)
                gpuCount += 1
            }
            if point.fanFraction.isFinite {
                fanFractionSum += Double(point.fanFraction)
                fanFractionCount += 1
            }
            if point.fanRPM.isFinite {
                fanRPMSum += Double(point.fanRPM)
                fanRPMCount += 1
            }
            if point.storageFraction.isFinite {
                storageFractionLast = point.storageFraction
                storageUsedLast = point.storageUsedGB
                storageTotalLast = point.storageTotalGB
            }
            if point.cpuTemp.isFinite {
                cpuTempSum += Double(point.cpuTemp)
                cpuTempCount += 1
            }
            if point.gpuTemp.isFinite {
                gpuTempSum += Double(point.gpuTemp)
                gpuTempCount += 1
            }
        }

        func finalized(bucketSize: Double) -> HistoryPoint? {
            guard count > 0 else { return nil }
            let n = Double(count)
            return HistoryPoint(
                timestamp: min(lastTimestamp, slotStart + bucketSize),
                cpu: Float(cpuSum / n),
                cpuPeak: cpuPeak,
                cpuUser: Float(cpuUserSum / n),
                cpuSystem: Float(cpuSystemSum / n),
                memoryFraction: Float(memFractionSum / n),
                memoryUsedGB: Float(memUsedSum / n),
                memoryTotalGB: memTotalLast,
                swapUsedGB: Float(swapSum / n),
                gpu: gpuCount > 0 ? Float(gpuSum / Double(gpuCount)) : .nan,
                gpuPeak: gpuCount > 0 ? gpuPeak : .nan,
                fanFraction: fanFractionCount > 0 ? Float(fanFractionSum / Double(fanFractionCount)) : .nan,
                fanRPM: fanRPMCount > 0 ? Float(fanRPMSum / Double(fanRPMCount)) : .nan,
                storageFraction: storageFractionLast,
                storageUsedGB: storageUsedLast,
                storageTotalGB: storageTotalLast,
                cpuTemp: cpuTempCount > 0 ? Float(cpuTempSum / Double(cpuTempCount)) : .nan,
                gpuTemp: gpuTempCount > 0 ? Float(gpuTempSum / Double(gpuTempCount)) : .nan
            )
        }
    }

    private var fine: [HistoryPoint] = []
    private var minute: [HistoryPoint] = []
    private var quarterHour: [HistoryPoint] = []
    private var minuteAccumulator = BucketAccumulator()
    private var quarterHourAccumulator = BucketAccumulator()

    private let storageURL: URL?
    private var dirty = false
    private var lastFlushAt: TimeInterval = 0
    private var flushTask: Task<Void, Never>?

    /// Default persistence path inside Application Support when running as the bundled app.
    static var defaultStorageURL: URL? {
        guard Bundle.main.bundleIdentifier != nil,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return appSupport.appendingPathComponent("Siliscope/history.bin", isDirectory: false)
    }

    init(storageURL: URL? = nil, now: TimeInterval = Date.now.timeIntervalSince1970) {
        self.storageURL = storageURL
        if let storageURL {
            load(from: storageURL, now: now)
        }
        lastFlushAt = now
    }

    var totalStoredPoints: Int {
        fine.count + minute.count + quarterHour.count
    }

    var oldestTimestamp: TimeInterval? {
        quarterHour.first?.timestamp ?? minute.first?.timestamp ?? fine.first?.timestamp
    }

    var latestPoint: HistoryPoint? {
        fine.last ?? minuteAccumulator.finalized(bucketSize: Self.minuteBucket) ?? minute.last ?? quarterHour.last
    }

    /// O(1) append in steady state. Trims expired samples lazily and schedules periodic disk flushes.
    func record(_ point: HistoryPoint) {
        let now = point.timestamp
        // Reject backwards clock jumps into the past relative to the newest sample.
        if let last = fine.last, now < last.timestamp { return }

        fine.append(point)
        trim(&fine, cutoff: now - Self.fineRetention, limit: Self.fineLimit)

        updateBucket(
            point: point,
            bucketSize: Self.minuteBucket,
            retention: Self.minuteRetention,
            limit: Self.minuteLimit,
            accumulator: &minuteAccumulator,
            tier: &minute
        )
        updateBucket(
            point: point,
            bucketSize: Self.quarterHourBucket,
            retention: Self.quarterHourRetention,
            limit: Self.quarterHourLimit,
            accumulator: &quarterHourAccumulator,
            tier: &quarterHour
        )

        dirty = true
        if storageURL != nil, now - lastFlushAt >= Self.flushInterval {
            scheduleAsyncFlush(at: now)
        }
    }

    /// Returns the points covering `range` up to `now`, picking the finest tier with coverage.
    func points(for range: HistoryRange, now: TimeInterval = Date.now.timeIntervalSince1970) -> [HistoryPoint] {
        let cutoff = now - range.duration
        let fineSlice = slice(fine, since: cutoff)

        switch range {
        case .fifteenMinutes, .oneHour:
            return fineSlice
        case .sixHours, .twentyFourHours:
            let minuteSlice = combinedSlice(minute, accumulator: minuteAccumulator, bucketSize: Self.minuteBucket, since: cutoff)
            // If all recorded data so far fits inside the fine tier, keep full resolution.
            if let firstMinute = minuteSlice.first, let firstFine = fineSlice.first,
               firstFine.timestamp <= firstMinute.timestamp + Self.minuteBucket, fineSlice.count > minuteSlice.count {
                return fineSlice
            }
            return minuteSlice.isEmpty ? fineSlice : minuteSlice
        case .sevenDays:
            let quarterSlice = combinedSlice(quarterHour, accumulator: quarterHourAccumulator, bucketSize: Self.quarterHourBucket, since: cutoff)
            let minuteSlice = combinedSlice(minute, accumulator: minuteAccumulator, bucketSize: Self.minuteBucket, since: cutoff)
            if let firstQuarter = quarterSlice.first, let firstMinute = minuteSlice.first,
               firstMinute.timestamp <= firstQuarter.timestamp + Self.quarterHourBucket, minuteSlice.count > quarterSlice.count {
                if let firstFine = fineSlice.first,
                   firstFine.timestamp <= firstMinute.timestamp + Self.minuteBucket, fineSlice.count > minuteSlice.count {
                    return fineSlice
                }
                return minuteSlice
            }
            if !quarterSlice.isEmpty { return quarterSlice }
            return minuteSlice.isEmpty ? fineSlice : minuteSlice
        }
    }

    /// Peak-preserving bucket downsampling to cap GPU path vertices while retaining spikes and gaps.
    nonisolated static func downsample(_ points: [HistoryPoint], maxPoints: Int, gapThreshold: TimeInterval) -> [HistoryPoint] {
        guard maxPoints >= 4, points.count > maxPoints else { return points }
        // Split into contiguous segments around gaps so downsampling never bridges across sleep.
        var segments: [ArraySlice<HistoryPoint>] = []
        var start = points.startIndex
        for index in points.indices.dropFirst() {
            if points[index].timestamp - points[index - 1].timestamp > gapThreshold {
                segments.append(points[start..<index])
                start = index
            }
        }
        segments.append(points[start..<points.endIndex])

        let total = points.count
        var output: [HistoryPoint] = []
        output.reserveCapacity(maxPoints + segments.count)
        for segment in segments {
            let quota = max(2, Int((Double(segment.count) / Double(total) * Double(maxPoints)).rounded()))
            if segment.count <= quota {
                output.append(contentsOf: segment)
                continue
            }
            // Always keep the first and last point of every contiguous segment.
            output.append(segment.first!)
            let inner = segment.dropFirst().dropLast()
            let buckets = max(1, quota - 2)
            let step = Double(inner.count) / Double(buckets)
            let base = inner.startIndex
            for bucket in 0..<buckets {
                let lo = base + Int(Double(bucket) * step)
                let hi = min(inner.endIndex, base + Int(Double(bucket + 1) * step))
                guard lo < hi else { continue }
                var acc = BucketAccumulator()
                for idx in lo..<hi {
                    acc.add(inner[idx], slot: inner[lo].timestamp)
                }
                if let merged = acc.finalized(bucketSize: inner[hi - 1].timestamp - inner[lo].timestamp) {
                    output.append(merged)
                }
            }
            output.append(segment.last!)
        }
        return output
    }

    func clear() {
        fine.removeAll()
        minute.removeAll()
        quarterHour.removeAll()
        minuteAccumulator = BucketAccumulator()
        quarterHourAccumulator = BucketAccumulator()
        dirty = false
        flushTask?.cancel()
        flushTask = nil
        if let storageURL {
            try? FileManager.default.removeItem(at: storageURL)
        }
    }

    /// Synchronous atomic write for clean shutdown / sleep. No-op when unchanged.
    func flushSynchronously() {
        flushTask?.cancel()
        flushTask = nil
        guard dirty, let storageURL else { return }
        let data = encodeSnapshot()
        dirty = false
        lastFlushAt = Date.now.timeIntervalSince1970
        Self.write(data, to: storageURL)
    }

    // MARK: - Private helpers

    private func updateBucket(
        point: HistoryPoint,
        bucketSize: Double,
        retention: TimeInterval,
        limit: Int,
        accumulator: inout BucketAccumulator,
        tier: inout [HistoryPoint]
    ) {
        let slot = floor(point.timestamp / bucketSize) * bucketSize
        if accumulator.count > 0 && slot != accumulator.slotStart {
            if let finished = accumulator.finalized(bucketSize: bucketSize) {
                tier.append(finished)
                trim(&tier, cutoff: point.timestamp - retention, limit: limit)
            }
            accumulator = BucketAccumulator()
        }
        accumulator.add(point, slot: slot)
    }

    private func trim(_ array: inout [HistoryPoint], cutoff: TimeInterval, limit: Int) {
        var dropCount = 0
        while dropCount < array.count && array[dropCount].timestamp < cutoff {
            dropCount += 1
        }
        let excess = (array.count - dropCount) - limit
        if excess > 0 { dropCount += excess }
        if dropCount > 0 {
            array.removeFirst(dropCount)
        }
    }

    private func slice(_ array: [HistoryPoint], since cutoff: TimeInterval) -> [HistoryPoint] {
        // Binary search: arrays are strictly monotonic in timestamp.
        var lo = 0, hi = array.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if array[mid].timestamp < cutoff { lo = mid + 1 } else { hi = mid }
        }
        return lo < array.count ? Array(array[lo...]) : []
    }

    private func combinedSlice(
        _ array: [HistoryPoint],
        accumulator: BucketAccumulator,
        bucketSize: Double,
        since cutoff: TimeInterval
    ) -> [HistoryPoint] {
        var result = slice(array, since: cutoff)
        if let live = accumulator.finalized(bucketSize: bucketSize), live.timestamp >= cutoff {
            if result.last?.timestamp != live.timestamp {
                result.append(live)
            }
        }
        return result
    }

    private func scheduleAsyncFlush(at now: TimeInterval) {
        guard let storageURL else { return }
        let data = encodeSnapshot()
        dirty = false
        lastFlushAt = now
        flushTask?.cancel()
        flushTask = Task.detached(priority: .utility) {
            Self.write(data, to: storageURL)
        }
    }

    private func encodeSnapshot() -> Data {
        var minuteSnapshot = minute
        if let live = minuteAccumulator.finalized(bucketSize: Self.minuteBucket),
           minuteSnapshot.last?.timestamp != live.timestamp {
            minuteSnapshot.append(live)
        }
        var quarterSnapshot = quarterHour
        if let live = quarterHourAccumulator.finalized(bucketSize: Self.quarterHourBucket),
           quarterSnapshot.last?.timestamp != live.timestamp {
            quarterSnapshot.append(live)
        }

        let headerSize = 20
        let totalCount = fine.count + minuteSnapshot.count + quarterSnapshot.count
        var data = Data()
        data.reserveCapacity(headerSize + totalCount * HistoryPoint.encodedSize)
        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendUInt32(Self.fileMagic)
        appendUInt32(Self.fileVersion)
        appendUInt32(UInt32(fine.count))
        appendUInt32(UInt32(minuteSnapshot.count))
        appendUInt32(UInt32(quarterSnapshot.count))
        for point in fine { point.encode(into: &data) }
        for point in minuteSnapshot { point.encode(into: &data) }
        for point in quarterSnapshot { point.encode(into: &data) }
        return data
    }

    private func load(from url: URL, now: TimeInterval) {
        guard let data = try? Data(contentsOf: url), data.count >= 20 else { return }
        data.withUnsafeBytes { bytes in
            let magic = bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
            let version = bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian
            guard magic == Self.fileMagic, version == Self.fileVersion else { return }
            let fineCount = Int(bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian)
            let minuteCount = Int(bytes.loadUnaligned(fromByteOffset: 12, as: UInt32.self).littleEndian)
            let quarterCount = Int(bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian)
            guard fineCount <= Self.fineLimit + 2,
                  minuteCount <= Self.minuteLimit + 2,
                  quarterCount <= Self.quarterHourLimit + 2 else { return }
            let expectedSize = 20 + (fineCount + minuteCount + quarterCount) * HistoryPoint.encodedSize
            guard bytes.count == expectedSize else { return }

            var offset = 20
            func readTier(count: Int, cutoff: TimeInterval, limit: Int) -> [HistoryPoint] {
                var result: [HistoryPoint] = []
                result.reserveCapacity(count)
                for _ in 0..<count {
                    let point = HistoryPoint.decode(from: bytes, at: offset)
                    offset += HistoryPoint.encodedSize
                    if point.timestamp.isFinite, point.timestamp >= cutoff, point.timestamp <= now + 60 {
                        result.append(point)
                    }
                }
                if result.count > limit { result.removeFirst(result.count - limit) }
                return result
            }
            fine = readTier(count: fineCount, cutoff: now - Self.fineRetention, limit: Self.fineLimit)
            minute = readTier(count: minuteCount, cutoff: now - Self.minuteRetention, limit: Self.minuteLimit)
            quarterHour = readTier(count: quarterCount, cutoff: now - Self.quarterHourRetention, limit: Self.quarterHourLimit)
        }
    }

    private nonisolated static func write(_ data: Data, to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
