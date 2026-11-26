import Foundation
import IOKit

/// Fixed layout of the chip, read once at launch.
struct ChipInfo: Sendable {
    struct Cluster: Sendable {
        /// System name of the performance tier: "Super", "Performance", "Efficiency".
        let name: String
        let cores: Int

        /// "CPU super", "CPU performance", "CPU efficiency"
        var title: String {
            switch name {
            case "Super": String(localized: "CPU super")
            case "Performance": String(localized: "CPU performance")
            case "Efficiency": String(localized: "CPU efficiency")
            default: "CPU \(name.lowercased())"
            }
        }
    }

    static let current = ChipInfo.read()

    /// One group per hw.perflevel tier, from the fastest to the most efficient: two up to M5, three on M6.
    /// The system counts the cores, so binned variants with disabled cores stay right.
    var clusters: [Cluster]
    var cpuCores: Int
    var gpuCores: Int?

    static func read() -> ChipInfo {
        // On M5, perflevel0 = Super cores and perflevel1 = Performance cores: read the names.
        let levels = Int(Sysctl.integer("hw.nperflevels") ?? 0)
        let clusters = (0..<levels).compactMap { level -> Cluster? in
            guard let cores = Sysctl.integer("hw.perflevel\(level).logicalcpu"), cores > 0 else { return nil }
            return Cluster(name: Sysctl.string("hw.perflevel\(level).name") ?? "Level \(level)", cores: Int(cores))
        }
        return ChipInfo(clusters: clusters, cpuCores: Int(Sysctl.integer("hw.logicalcpu") ?? 0),
                        gpuCores: gpuCoreCount())
    }

    /// "gpu-core-count" property of the AGX driver (Apple silicon only).
    private static func gpuCoreCount() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var cores: Int?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let count = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, nil, 0)?
                .takeRetainedValue() as? NSNumber, count.intValue > 0 {
                cores = max(cores ?? 0, count.intValue)
            }
        }
        return cores
    }
}
