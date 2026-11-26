import Foundation

struct FanReading: Identifiable, Sendable {
    /// SMC index: keys F<index>Ac…
    let index: Int
    /// Measured speed, in revolutions per minute.
    var rpm: Double
    /// Declared maximum speed (F<index>Mx), nil when missing or inconsistent.
    var maximumRPM: Double? = nil

    var id: Int { index }
    var name: String { String(localized: "Fan \(index + 1)") }
    /// MacBook Pros stop their fans when idle.
    var isStopped: Bool { rpm < 1 }
    /// Share of the maximum speed, between 0 and 1.
    var fraction: Double? {
        guard let maximumRPM else { return nil }
        return min(max(rpm / maximumRPM, 0), 1)
    }

    /// Average share of the maximum; nil when no maximum is readable.
    static func averageFraction(_ fans: [FanReading]) -> Double? {
        let fractions = fans.compactMap(\.fraction)
        return fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
    }
}

/// Owned by the Sampler actor only. A Mac without fans gets an empty list.
final class FanSampler {
    private static let maximumFans = 8
    private let smc = SMCReader()

    func sample() -> [FanReading] {
        Self.readFans(read: smc.number)
    }

    /// Fans present, counted once at launch to lay out the tile before the first reading.
    static func count() -> Int {
        let smc = SMCReader()
        return count(read: smc.number)
    }

    /// A fan counts when its speed is readable, even zero (stopped when idle). `FNum` alone is not
    /// enough: a fan declared without a readable `F<n>Ac` would only give an empty tile.
    static func count(read: (String) -> Double?) -> Int {
        readFans(read: read).count
    }

    /// Catalog checked on a Mac17,9 (M5 Pro): Docs/Fans.md.
    static func readFans(read: (String) -> Double?) -> [FanReading] {
        guard let count = read("FNum"), count >= 1 else { return [] }
        return (0..<min(Int(count), maximumFans)).compactMap { index in
            guard let rpm = read("F\(index)Ac"), rpm.isFinite, rpm >= 0, rpm < 20_000 else { return nil }
            let maximum = read("F\(index)Mx").flatMap { $0.isFinite && $0 >= 1_000 && $0 < 20_000 ? $0 : nil }
            return FanReading(index: index, rpm: rpm, maximumRPM: maximum)
        }
    }
}
