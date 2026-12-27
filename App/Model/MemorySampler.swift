import Darwin

enum MemoryPressure: Sendable {
    case normal, warning, critical
}

struct MemorySnapshot: Sendable {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var swapUsed: UInt64 = 0
    var pressure: MemoryPressure = .normal

    /// Same definition as "Memory Used" in Activity Monitor.
    var used: UInt64 { app + wired + compressed }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

enum MemorySampler {
    /// Fixed at boot: read once instead of calling sysctl on every reading.
    private static let totalBytes = UInt64(Sysctl.integer("hw.memsize") ?? 0)
    private static let pageSize = UInt64(Sysctl.integer("hw.pagesize") ?? 16384)

    static func sample() -> MemorySnapshot {
        var snapshot = MemorySnapshot()
        snapshot.total = totalBytes

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let purgeable = UInt64(stats.purgeable_count)
            let anonymous = UInt64(stats.internal_page_count)
            snapshot.app = (anonymous > purgeable ? anonymous - purgeable : 0) * pageSize
            snapshot.wired = UInt64(stats.wire_count) * pageSize
            snapshot.compressed = UInt64(stats.compressor_page_count) * pageSize
            snapshot.cached = (UInt64(stats.external_page_count) + purgeable) * pageSize
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            snapshot.swapUsed = swap.xsu_used
        }

        switch Sysctl.integer("kern.memorystatus_vm_pressure_level") ?? 1 {
        case 4: snapshot.pressure = .critical
        case 2: snapshot.pressure = .warning
        default: snapshot.pressure = .normal
        }
        return snapshot
    }
}
