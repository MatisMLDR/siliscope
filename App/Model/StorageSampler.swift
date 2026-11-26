import Foundation

struct StorageSnapshot: Sendable {
    var total: UInt64
    var available: UInt64

    var used: UInt64 { total > available ? total - available : 0 }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// Used by the Sampler actor only. The volume changes slowly: the query, which works out the
/// purgeable space, is not repeated on every reading.
final class StorageSampler {
    private static let refreshInterval: TimeInterval = 60
    private var cached: StorageSnapshot?
    private var sampledAt: TimeInterval?

    func sample() -> StorageSnapshot? {
        let now = ProcessInfo.processInfo.systemUptime
        if let sampledAt, now - sampledAt < Self.refreshInterval, cached != nil {
            return cached
        }
        cached = Self.read()
        sampledAt = now
        return cached
    }

    /// "Available" as Finder and System Settings mean it: purgeable space counts as free.
    private static func read() -> StorageSnapshot? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacityForImportantUsage, available >= 0 else { return nil }
        return StorageSnapshot(total: UInt64(total), available: min(UInt64(available), UInt64(total)))
    }
}
