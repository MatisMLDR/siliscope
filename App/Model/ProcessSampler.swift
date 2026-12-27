import Darwin
import Foundation

/// What an app uses, helpers included.
struct AppUsage: Identifiable, Sendable {
    let id: String
    var name: String
    /// Path of the .app bundle, nil for a bare executable.
    var bundlePath: String?
    /// Percent of one core (100 = one full core), as in Activity Monitor.
    var cpu: Double = 0
    /// Percent of GPU time (100 = full GPU wall-clock time), as in Activity Monitor.
    var gpu: Double = 0
    var memory: UInt64 = 0
}

/// A process at the time of the reading.
struct ProcessUsage: Identifiable, Sendable {
    /// PID.
    let id: pid_t
    var parent: pid_t
    var uid: uid_t
    /// The kernel's short name, cut at 32 characters.
    var name: String
    /// Path of the executable, empty when unreadable.
    var path: String
    /// Grouping key of `AppUsage`: .app bundle, executable or name.
    var group: String
    var startedAt: Date?
    var cpu: Double = 0
    var gpu: Double = 0
    var memory: UInt64 = 0
}

struct ProcessSample: Sendable {
    var apps: [AppUsage]
    var processes: [ProcessUsage]
}

struct ProcessSampler {
    private struct CachedPath {
        let startedAt: TimeInterval
        let path: String
    }

    private struct CachedDeniedPath {
        let parent: pid_t
        let uid: uid_t
        let name: String
        let path: String
    }

    private var previousTimes: [pid_t: UInt64] = [:]
    private var previousStamp: UInt64 = 0
    private var displayNames: [String: String] = [:]
    /// Cached `proc_pidpath` results for alive PIDs: eliminates ~600 syscalls every 2 s.
    private var ownedPaths: [pid_t: CachedPath] = [:]
    private var deniedPaths: [pid_t: CachedDeniedPath] = [:]
    private let gpuSampler = ProcessGPUSampler()
    private let timebase: mach_timebase_info_data_t

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = info
    }

    mutating func reset() {
        previousTimes.removeAll(keepingCapacity: true)
        previousStamp = 0
        gpuSampler.reset()
    }

    /// CPU and GPU are measured between two calls: the first call after `reset()` returns 0% everywhere.
    mutating func sample() -> ProcessSample {
        let stamp = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousStamp == 0 ? 0 : Double(stamp - previousStamp)
        let gpuByPID = gpuSampler.sample()

        let allPIDs = LibProc.allPIDs()
        var times: [pid_t: UInt64] = [:]
        times.reserveCapacity(allPIDs.count)
        var nextOwnedPaths: [pid_t: CachedPath] = [:]
        nextOwnedPaths.reserveCapacity(ownedPaths.count)
        var nextDeniedPaths: [pid_t: CachedDeniedPath] = [:]
        nextDeniedPaths.reserveCapacity(deniedPaths.count)
        var groups: [String: AppUsage] = [:]
        groups.reserveCapacity(allPIDs.count / 2)
        var processes: [ProcessUsage] = []
        processes.reserveCapacity(allPIDs.count)
        var denied: [pid_t] = []

        for pid in allPIDs {
            guard let usage = LibProc.rusage(of: pid) else {
                denied.append(pid)
                continue
            }
            let time = (usage.ri_user_time + usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
            times[pid] = time
            var cpu = 0.0
            if elapsed > 0, let before = previousTimes[pid], time >= before {
                cpu = Double(time - before) / elapsed * 100
            }
            let info = LibProc.bsdInfo(of: pid)
            let path: String
            if let startedAt = info?.startedAt.timeIntervalSince1970 {
                if let cached = ownedPaths[pid], cached.startedAt == startedAt {
                    path = cached.path
                } else {
                    path = LibProc.path(of: pid)
                }
                nextOwnedPaths[pid] = CachedPath(startedAt: startedAt, path: path)
            } else {
                path = LibProc.path(of: pid)
            }
            add(ProcessUsage(id: pid, parent: info?.parent ?? 0, uid: info?.uid ?? getuid(), name: info?.name ?? "",
                             path: path, group: "", startedAt: info?.startedAt, cpu: cpu,
                             gpu: gpuByPID[pid] ?? 0, memory: usage.ri_phys_footprint),
                to: &groups, processes: &processes)
        }

        // Processes of other users (root…) refuse proc_pid_rusage: ps is setuid and sees them.
        if !denied.isEmpty {
            let deniedSet = Set(denied)
            let now = Date.now
            for entry in Self.psEntries(matching: deniedSet) {
                let path: String
                if let cached = deniedPaths[entry.pid],
                   cached.parent == entry.parent, cached.uid == entry.uid, cached.name == entry.name {
                    path = cached.path
                } else {
                    path = LibProc.path(of: entry.pid)
                }
                nextDeniedPaths[entry.pid] = CachedDeniedPath(parent: entry.parent, uid: entry.uid, name: entry.name, path: path)
                add(ProcessUsage(id: entry.pid, parent: entry.parent, uid: entry.uid, name: entry.name, path: path, group: "",
                                 startedAt: entry.elapsed.map { now.addingTimeInterval(-$0) }, cpu: entry.cpu,
                                 gpu: gpuByPID[entry.pid] ?? 0, memory: entry.memory),
                    to: &groups, processes: &processes)
            }
        }

        previousTimes = times
        ownedPaths = nextOwnedPaths
        deniedPaths = nextDeniedPaths
        previousStamp = stamp
        return ProcessSample(apps: Array(groups.values), processes: processes)
    }

    private mutating func add(_ process: ProcessUsage, to groups: inout [String: AppUsage], processes: inout [ProcessUsage]) {
        var process = process
        let pid = process.id
        let path = process.path
        let key: String
        var bundlePath: String?
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            key = bundle
            bundlePath = bundle
        } else if !path.isEmpty {
            key = path
        } else {
            key = process.name.isEmpty ? "pid-\(pid)" : process.name
        }

        if groups[key] == nil {
            let name: String
            if let bundlePath {
                name = displayName(forBundle: bundlePath)
            } else if !path.isEmpty {
                name = Self.executableName(path: path)
            } else {
                name = process.name.isEmpty ? "Process \(pid)" : process.name
            }
            groups[key] = AppUsage(id: key, name: name, bundlePath: bundlePath)
        }
        groups[key]?.cpu += process.cpu
        groups[key]?.gpu += process.gpu
        groups[key]?.memory += process.memory

        process.group = key
        if process.name.isEmpty {
            process.name = path.isEmpty ? "Process \(pid)" : (path as NSString).lastPathComponent
        } else if !path.isEmpty, process.name.allSatisfy({ $0.isNumber || $0 == "." }) {
            // The kernel names Claude Code "2.1.312", after its versioned executable.
            process.name = Self.executableName(path: path)
        }
        processes.append(process)
    }

    private mutating func displayName(forBundle path: String) -> String {
        if let cached = displayNames[path] { return cached }
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        displayNames[path] = name
        return name
    }

    /// An executable named after its version (`…/claude/versions/2.1.311`) takes the name of its tool.
    static func executableName(path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let isVersion = name.first?.isNumber == true && name.allSatisfy { $0.isNumber || $0 == "." }
        guard isVersion else { return name }
        var parent = (path as NSString).deletingLastPathComponent
        if (parent as NSString).lastPathComponent == "versions" {
            parent = (parent as NSString).deletingLastPathComponent
        }
        let tool = (parent as NSString).lastPathComponent
        return tool.isEmpty || tool == "/" ? name : "\(tool) \(name)"
    }

    /// `[[dd-]hh:]mm:ss`, the `etime` format of ps.
    static func elapsedSeconds(_ text: Substring) -> TimeInterval? {
        var days = 0
        var clock = text
        if let dash = text.firstIndex(of: "-") {
            guard let value = Int(text[..<dash]) else { return nil }
            days = value
            clock = text[text.index(after: dash)...]
        }
        let fields = clock.split(separator: ":")
        let parts = fields.compactMap { Int($0) }
        guard (2...3).contains(parts.count), parts.count == fields.count else { return nil }
        return TimeInterval(parts.reduce(0) { $0 * 60 + $1 } + days * 86_400)
    }

    private struct PSEntry {
        let pid: pid_t
        let parent: pid_t
        let uid: uid_t
        let cpu: Double
        let memory: UInt64
        let elapsed: TimeInterval?
        let name: String
    }

    /// Parses only lines whose PID is in `deniedSet`, skipping field splitting for the majority of
    /// processes that libproc already read.
    private static func psEntries(matching deniedSet: Set<pid_t>) -> [PSEntry] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pid=,ppid=,uid=,pcpu=,rss=,etime=,comm="]
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var entries: [PSEntry] = []
        entries.reserveCapacity(deniedSet.count)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let trimmed = line.drop(while: { $0 == " " })
            guard let firstSpace = trimmed.firstIndex(of: " "),
                  let pid = pid_t(trimmed[..<firstSpace]),
                  deniedSet.contains(pid) else { continue }
            let fields = trimmed[firstSpace...].split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard fields.count == 6,
                  let parent = pid_t(fields[0]),
                  let uid = uid_t(fields[1]),
                  let cpu = Double(fields[2]),
                  let rssKB = UInt64(fields[3])
            else { continue }
            entries.append(PSEntry(pid: pid, parent: parent, uid: uid, cpu: cpu, memory: rssKB * 1024,
                                   elapsed: elapsedSeconds(fields[4]), name: fields[5].trimmingCharacters(in: .whitespaces)))
        }
        return entries
    }
}
