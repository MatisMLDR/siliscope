import Foundation
import IOKit

enum GPUSampler {
    /// Overall GPU utilization (0...1), or nil when the driver does not expose it.
    static func sample() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var utilization: Double?
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?
                .takeRetainedValue() as? [String: Any],
                let percent = stats["Device Utilization %"] as? NSNumber
            else { continue }
            utilization = max(utilization ?? 0, min(percent.doubleValue / 100, 1))
        }
        return utilization
    }
}
