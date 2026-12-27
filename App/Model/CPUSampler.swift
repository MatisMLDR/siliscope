import Darwin

struct CPUSnapshot: Sendable {
    /// Fractions 0...1 of the total capacity (all cores together).
    var total: Double = 0
    var user: Double = 0
    var system: Double = 0
    var perCore: [Double] = []
}

enum Sysctl {
    static func integer(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

struct CPUSampler {
    private struct Ticks {
        var user: UInt32
        var system: UInt32
        var idle: UInt32
        var nice: UInt32
    }

    private var previous: [Ticks] = []
    private var current: [Ticks] = []

    /// Load since the last call. The first call only primes the counters.
    mutating func sample() -> CPUSnapshot {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info
        else { return CPUSnapshot() }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }

        let states = Int(CPU_STATE_MAX)
        let cores = Int(cpuCount)
        current.removeAll(keepingCapacity: true)
        current.reserveCapacity(cores)
        for core in 0..<cores {
            let base = core * states
            current.append(Ticks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ))
        }
        defer { swap(&previous, &current) }
        guard previous.count == current.count else { return CPUSnapshot() }

        var snapshot = CPUSnapshot()
        var userSum = 0.0, systemSum = 0.0, allSum = 0.0
        for index in 0..<cores {
            let now = current[index], before = previous[index]
            let user = Double(now.user &- before.user) + Double(now.nice &- before.nice)
            let system = Double(now.system &- before.system)
            let idle = Double(now.idle &- before.idle)
            userSum += user
            systemSum += system
            allSum += user + system + idle
        }
        if allSum > 0 {
            snapshot.user = userSum / allSum
            snapshot.system = systemSum / allSum
            snapshot.total = snapshot.user + snapshot.system
        }
        return snapshot
    }
}
