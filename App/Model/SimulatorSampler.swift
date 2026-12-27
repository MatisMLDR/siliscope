import AppKit
import Darwin
import Foundation

/// A running simulator: its `launchd_sim`, everything it launched and its Metal hosts.
struct SimulatorUsage: Identifiable, Sendable {
    /// UDID of the simulator.
    let id: String
    var name: String
    /// "iOS 27.0", nil when device.plist is unreadable.
    var runtime: String?
    /// Folder of the simulator set, for `simctl --set` (Xcode keeps its test clones elsewhere).
    var deviceSetPath: String
    var bootedAt: Date?
    /// Percent of one core (100 = one full core), like the apps.
    var cpu: Double = 0
    /// Percent of GPU time (100 = full GPU wall-clock time), like the apps.
    var gpu: Double = 0
    var memory: UInt64 = 0
    var processCount = 0
    /// Processes credited to the simulator, Metal hosts included.
    var pids: [pid_t] = []
    /// Apps installed in the simulator (not the iOS system) that are running.
    var apps: [String] = []
}

extension SimulatorUsage {
    /// SF Symbol of the device: the platform comes from the runtime, iPad from the name.
    var symbol: String {
        let platform = runtime?.split(separator: " ").first ?? ""
        switch platform {
        case "watchOS": return "applewatch"
        case "tvOS": return "appletv"
        case "visionOS", "xrOS": return "visionpro"
        default: return name.hasPrefix("iPad") ? "ipad" : "iphone"
        }
    }
}

/// Reading without a subprocess: process tree from libproc, identity from device.plist.
struct SimulatorSampler {
    private struct Device {
        var name: String
        var runtime: String?
    }

    private struct Member {
        let pid: pid_t
        let simulator: Int
    }

    private var previousTimes: [pid_t: UInt64] = [:]
    private var previousStamp: UInt64 = 0
    /// A process's path and UDID never change: read again only for a new PID.
    private var paths: [pid_t: String] = [:]
    private var deviceDirectories: [pid_t: String] = [:]
    private var devices: [String: Device] = [:]
    private let timebase: mach_timebase_info_data_t

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = info
    }

    mutating func reset() {
        previousTimes = [:]
        previousStamp = 0
    }

    /// Fast path shared with `ProcessSampler`: reuses the already-read processes, paths, CPU, GPU and
    /// memory, eliminating duplicate `allPIDs`, `bsdInfo` and `rusage` syscalls on every 2 s tick.
    mutating func sample(from processes: [ProcessUsage]) -> [SimulatorUsage] {
        let alive = Set(processes.map(\.id))
        deviceDirectories = deviceDirectories.filter { alive.contains($0.key) }

        var simulators: [SimulatorUsage] = []
        var byPID: [pid_t: ProcessUsage] = [:]
        byPID.reserveCapacity(processes.count)
        var children: [pid_t: [pid_t]] = [:]
        for process in processes {
            byPID[process.id] = process
            children[process.parent, default: []].append(process.id)
        }

        var members: [Member] = []
        for process in processes where process.name == "launchd_sim" {
            guard let directory = deviceDirectory(of: process.id) else { continue }
            let udid = (directory as NSString).lastPathComponent
            let device = device(udid: udid, directory: directory)
            let index = simulators.count
            simulators.append(SimulatorUsage(
                id: udid, name: device.name, runtime: device.runtime,
                deviceSetPath: (directory as NSString).deletingLastPathComponent,
                bootedAt: process.startedAt
            ))
            var stack = [process.id]
            while let pid = stack.popLast() {
                members.append(Member(pid: pid, simulator: index))
                stack.append(contentsOf: children[pid] ?? [])
            }
        }
        guard !simulators.isEmpty else { return [] }

        let names = simulators.map(\.name)
        for process in processes {
            guard let index = Self.metalHostOwner(processName: process.name, deviceNames: names) else { continue }
            members.append(Member(pid: process.id, simulator: index))
        }

        var apps = Array(repeating: Set<String>(), count: simulators.count)
        for member in members {
            guard let process = byPID[member.pid] else { continue }
            simulators[member.simulator].cpu += process.cpu
            simulators[member.simulator].gpu += process.gpu
            simulators[member.simulator].memory += process.memory
            simulators[member.simulator].processCount += 1
            simulators[member.simulator].pids.append(member.pid)
            if let app = Self.installedAppName(path: process.path) {
                apps[member.simulator].insert(app)
            }
        }
        for index in simulators.indices {
            simulators[index].apps = apps[index].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        return simulators.sorted { $0.memory > $1.memory }
    }

    /// Standalone reading (used by `SimulatorChecks`): CPU is measured between two calls, so the first
    /// call after `reset()` returns 0% everywhere.
    mutating func sample() -> [SimulatorUsage] {
        let stamp = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousStamp == 0 ? 0 : Double(stamp - previousStamp)
        let processes = LibProc.allPIDs().compactMap { pid in LibProc.bsdInfo(of: pid).map { (pid: pid, info: $0) } }
        let alive = Set(processes.map(\.pid))
        paths = paths.filter { alive.contains($0.key) }
        deviceDirectories = deviceDirectories.filter { alive.contains($0.key) }

        var simulators: [SimulatorUsage] = []
        var members: [Member] = []
        var children: [pid_t: [pid_t]] = [:]
        for process in processes {
            children[process.info.parent, default: []].append(process.pid)
        }
        for process in processes where process.info.name == "launchd_sim" {
            guard let directory = deviceDirectory(of: process.pid) else { continue }
            let udid = (directory as NSString).lastPathComponent
            let device = device(udid: udid, directory: directory)
            let index = simulators.count
            simulators.append(SimulatorUsage(
                id: udid, name: device.name, runtime: device.runtime,
                deviceSetPath: (directory as NSString).deletingLastPathComponent,
                bootedAt: process.info.startedAt
            ))
            var stack = [process.pid]
            while let pid = stack.popLast() {
                members.append(Member(pid: pid, simulator: index))
                stack.append(contentsOf: children[pid] ?? [])
            }
        }
        guard !simulators.isEmpty else {
            previousTimes = [:]
            previousStamp = stamp
            return []
        }

        // Metal hosts are XPC services of the Mac: only their name points to the simulator.
        let names = simulators.map(\.name)
        for process in processes {
            guard let index = Self.metalHostOwner(processName: process.info.name, deviceNames: names) else { continue }
            members.append(Member(pid: process.pid, simulator: index))
        }

        var times: [pid_t: UInt64] = [:]
        var apps = Array(repeating: Set<String>(), count: simulators.count)
        for member in members {
            guard let usage = LibProc.rusage(of: member.pid) else { continue }
            let time = (usage.ri_user_time + usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
            times[member.pid] = time
            if elapsed > 0, let before = previousTimes[member.pid], time >= before {
                simulators[member.simulator].cpu += Double(time - before) / elapsed * 100
            }
            simulators[member.simulator].memory += usage.ri_phys_footprint
            simulators[member.simulator].processCount += 1
            simulators[member.simulator].pids.append(member.pid)
            if let app = Self.installedAppName(path: path(of: member.pid)) {
                apps[member.simulator].insert(app)
            }
        }
        for index in simulators.indices {
            simulators[index].apps = apps[index].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        previousTimes = times
        previousStamp = stamp
        return simulators.sorted { $0.memory > $1.memory }
    }

    // MARK: - Identity

    private mutating func deviceDirectory(of pid: pid_t) -> String? {
        if let cached = deviceDirectories[pid] { return cached }
        guard let directory = Self.deviceDirectory(arguments: LibProc.arguments(of: pid)) else { return nil }
        deviceDirectories[pid] = directory
        return directory
    }

    private mutating func device(udid: String, directory: String) -> Device {
        if let cached = devices[udid] { return cached }
        let plist = NSDictionary(contentsOfFile: (directory as NSString).appendingPathComponent("device.plist"))
        let device = Device(
            name: plist?["name"] as? String ?? String(localized: "Simulator \(String(udid.prefix(8)))"),
            runtime: (plist?["runtime"] as? String).flatMap(Self.runtimeLabel)
        )
        // An unreadable name can come from a device being created: try again at the next reading.
        if plist != nil { devices[udid] = device }
        return device
    }

    private mutating func path(of pid: pid_t) -> String {
        if let cached = paths[pid] { return cached }
        let path = LibProc.path(of: pid)
        paths[pid] = path
        return path
    }

    /// `launchd_sim …/Devices/<UDID>/data/var/run/launchd_bootstrap.plist` → `…/Devices/<UDID>`
    static func deviceDirectory(arguments: [String]) -> String? {
        for argument in arguments {
            guard let range = argument.range(of: "/data/var/run/") else { continue }
            let directory = String(argument[..<range.lowerBound])
            guard UUID(uuidString: (directory as NSString).lastPathComponent) != nil else { continue }
            return directory
        }
        return nil
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-0` → "iOS 27.0"
    static func runtimeLabel(_ identifier: String) -> String? {
        guard let suffix = identifier.split(separator: ".").last else { return nil }
        let parts = suffix.split(separator: "-")
        guard parts.count >= 2 else { return nil }
        return "\(parts[0]) \(parts.dropFirst().joined(separator: "."))"
    }

    /// `SimMetalHost (iPhone 18 Pro: default)`, cut at 32 characters by the kernel.
    static func metalHostOwner(processName: String, deviceNames: [String]) -> Int? {
        let prefix = "SimMetalHost ("
        guard processName.hasPrefix(prefix) else { return nil }
        let rest = processName.dropFirst(prefix.count)
        guard !rest.isEmpty else { return nil }
        let matches = deviceNames.indices.filter { index in
            let label = deviceNames[index] + ":"
            return rest.hasPrefix(label) || label.hasPrefix(rest)
        }
        // Two simulators that cannot be told apart: credit nothing rather than guess wrong.
        return matches.count == 1 ? matches[0] : nil
    }

    /// App installed by Xcode or simctl, extensions included; the iOS system is ignored.
    static func installedAppName(path: String) -> String? {
        guard let range = path.range(of: "/data/Containers/Bundle/Application/") else { return nil }
        let component = path[range.upperBound...].split(separator: "/").first { $0.hasSuffix(".app") }
        return component.map { String($0.dropLast(4)) }
    }
}

/// Shutdown through `simctl`: the same path as Xcode, which closes the simulator's apps cleanly.
enum SimulatorControl {
    /// Returns nil when the simulator is shut down, otherwise simctl's error message.
    static func shutDown(_ simulator: SimulatorUsage) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["simctl", "--set", simulator.deviceSetPath, "shutdown", simulator.id]
            process.environment = toolEnvironment()
            let errors = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            process.terminationHandler = { process in
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                let message = String(decoding: data, as: UTF8.self)
                // Already shut down in the meantime (by Xcode or another click): that is the wanted result.
                guard process.terminationStatus != 0, !message.contains("current state: Shutdown") else {
                    return continuation.resume(returning: nil)
                }
                let firstLine = message
                    .split(separator: "\n").first.map(String.init) ?? String(localized: "simctl failed (\(process.terminationStatus))")
                continuation.resume(returning: firstLine)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: error.localizedDescription)
            }
        }
    }

    /// Developer folder to force on `xcrun`, or nil when the `xcode-select` choice already has simctl.
    static func developerDirectoryOverride(
        selected: String?,
        installedXcode: String?,
        hasSimctl: (String) -> Bool
    ) -> String? {
        if let selected, hasSimctl(selected) { return nil }
        return installedXcode.flatMap { hasSimctl($0) ? $0 : nil }
    }

    /// `xcode-select` can point at the Command Line Tools, which have no simctl: Xcode is used instead.
    private static func toolEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        guard environment["DEVELOPER_DIR"] == nil else { return environment }
        let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        let xcode = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")?
            .appendingPathComponent("Contents/Developer").path
        let override = developerDirectoryOverride(selected: selected, installedXcode: xcode) {
            FileManager.default.isExecutableFile(atPath: "\($0)/usr/bin/simctl")
        }
        if let override { environment["DEVELOPER_DIR"] = override }
        return environment
    }
}
