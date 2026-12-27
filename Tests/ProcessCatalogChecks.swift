import Darwin
import Foundation

/// Standalone check: process sorting, ps and KERN_PROCARGS2 parsing, real reading
/// and life cycle of the Processes window.
@main
struct ProcessCatalogChecks {
    @MainActor
    static func main() async throws {
        precondition(ProcessSampler.elapsedSeconds("05:07") == 307)
        precondition(ProcessSampler.elapsedSeconds("02:05:07") == 7507)
        precondition(ProcessSampler.elapsedSeconds("3-02:05:07") == 3 * 86_400 + 7507)
        precondition(ProcessSampler.elapsedSeconds("abc") == nil && ProcessSampler.elapsedSeconds("1:2:3:4") == nil)

        precondition(ProcessSampler.executableName(path: "/Users/me/.local/share/claude/versions/2.1.311") == "claude 2.1.311",
                     "Executable named after its version")
        precondition(ProcessSampler.executableName(path: "/opt/homebrew/bin/node") == "node")
        precondition(ProcessSampler.executableName(path: "/usr/local/bin/python3.12") == "python3.12")

        var bytes = withUnsafeBytes(of: Int32(3)) { Array($0) }
        bytes += Array("/bin/zsh".utf8) + [0, 0, 0, 0]
        bytes += Array("zsh".utf8) + [0] + [0] + Array("-c".utf8) + [0]
        bytes += Array("HOME=/Users/me".utf8) + [0]
        precondition(LibProc.parseArguments(bytes) == ["zsh", "", "-c"], "argv without the environment, empty arguments kept")
        precondition(LibProc.parseArguments([1, 0]) == [], "Truncated buffer")
        print("OK: etime, executable names and command line.")

        var catalog = ProcessCatalog()
        let me = getuid()
        precondition(catalog.kind(path: "/usr/libexec/logd", bundlePath: nil, uid: 0, currentUID: me) == .system)
        precondition(catalog.kind(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                                  bundlePath: "/System/Library/CoreServices/Finder.app", uid: me, currentUID: me) == .app,
                     "An Apple app with a window stays an app")
        precondition(catalog.kind(path: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter",
                                  bundlePath: "/System/Library/CoreServices/ControlCenter.app", uid: me, currentUID: me) == .system,
                     "Apple agent without a window")
        precondition(catalog.kind(path: "/opt/homebrew/bin/node", bundlePath: nil, uid: me, currentUID: me) == .background)
        precondition(catalog.kind(path: "/bin/zsh", bundlePath: nil, uid: me, currentUID: me) == .background,
                     "Tools in /bin and /usr/bin are launched by someone: background")
        precondition(catalog.kind(path: "/Library/PrivilegedHelperTools/com.docker.vmnetd", bundlePath: nil, uid: 0, currentUID: me) == .background,
                     "A third-party root service stays visible in the background")
        precondition(catalog.kind(path: "", bundlePath: nil, uid: 0, currentUID: me) == .system)

        let simulator = SimulatorUsage(id: "UDID", name: "iPhone", runtime: "iOS 27.0", deviceSetPath: "/Devices", pids: [20, 21])
        let processes = [
            ProcessUsage(id: 10, parent: 1, uid: me, name: "node", path: "/opt/homebrew/bin/node", group: "/opt/homebrew/bin/node",
                         startedAt: Date(timeIntervalSince1970: 200), cpu: 5, gpu: 2.5, memory: 100),
            ProcessUsage(id: 11, parent: 10, uid: me, name: "node", path: "/opt/homebrew/bin/node", group: "/opt/homebrew/bin/node",
                         startedAt: Date(timeIntervalSince1970: 100), cpu: 20, gpu: 7.5, memory: 50),
            ProcessUsage(id: 12, parent: 1, uid: 0, name: "logd", path: "/usr/libexec/logd", group: "/usr/libexec/logd", cpu: 1, memory: 10),
            ProcessUsage(id: 20, parent: 1, uid: me, name: "launchd_sim", path: "/sim/launchd_sim", group: "/sim/launchd_sim", cpu: 2, memory: 30),
            ProcessUsage(id: 21, parent: 20, uid: me, name: "SpringBoard", path: "/sim/SpringBoard", group: "/sim/SpringBoard", cpu: 3, gpu: 12.0, memory: 40),
        ]
        let groups = Dictionary(uniqueKeysWithValues: catalog.groups(processes: processes, simulators: [simulator]).map { ($0.id, $0) })
        precondition(groups.count == 3, "node, logd and the simulator")
        let node = groups["/opt/homebrew/bin/node"]!
        precondition(node.kind == .background && node.cpu == 25 && node.gpu == 10 && node.memory == 150 && node.userOwned)
        precondition(node.processes.map(\.id) == [11, 10], "Processes sorted by CPU")
        precondition(node.startedAt == Date(timeIntervalSince1970: 100), "The group dates from its oldest process")
        precondition(groups["/usr/libexec/logd"]!.kind == .system && !groups["/usr/libexec/logd"]!.userOwned)
        let sim = groups["simulator:UDID"]!
        precondition(sim.kind == .simulator && sim.name == "iPhone" && sim.processes.count == 2 && sim.gpu == 12 && sim.memory == 70,
                     "A simulator's processes form a single row")
        print("OK: app, background, system and simulator sorting.")

        precondition(ProcessControl.terminate(getpid(), force: false) != nil, "Siliscope does not end itself from here")
        precondition(ProcessControl.terminate(1, force: false) != nil, "launchd is protected")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        precondition(ProcessControl.terminate(child.processIdentifier, force: false) == nil, "SIGTERM sent")
        child.waitUntilExit()
        precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGTERM)
        precondition(ProcessControl.terminate(child.processIdentifier, force: true) == nil, "Process already ended: not an error")
        print("OK: ending a process.")

        var sampler = ProcessSampler()
        _ = sampler.sample()
        try await Task.sleep(for: .seconds(1))
        let sample = sampler.sample()
        let live = catalog.groups(processes: sample.processes, simulators: [])
        precondition(sample.processes.count > 100 && sample.processes.contains { $0.uid == 0 && $0.startedAt != nil },
                     "Root processes read with their age through ps")
        precondition(sample.processes.contains { $0.id == getpid() && !LibProc.arguments(of: $0.id).isEmpty })
        for kind in ProcessKind.allCases {
            let rows = live.filter { $0.kind == kind }
            let top = rows.sorted { $0.memory > $1.memory }.prefix(4).map { "\($0.name) \(Fmt.bytes($0.memory))" }
            print("\(kind.pluralLabel): \(rows.count) groups, \(rows.reduce(0) { $0 + $1.processes.count }) processes — \(top.joined(separator: ", "))")
        }
        precondition(live.contains { $0.kind == .system } && live.contains { $0.kind == .background })

        let monitor = SystemMonitor(defaults: UserDefaults(suiteName: "app.matis.siliscope.catalog-checks.\(UUID().uuidString)")!)
        defer { monitor.stop() }
        monitor.processWindowVisible = true
        try await waitUntil { !monitor.processGroups.isEmpty }
        precondition(!monitor.apps.isEmpty, "The window alone is enough to read the processes")
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.processTrends.values.contains { $0.cpu.count >= 2 && $0.gpu.count >= 2 }, "Trends build up while the window is open")
        monitor.panelVisible = true
        monitor.panelVisible = false
        try await Task.sleep(for: .milliseconds(2300))
        precondition(!monitor.processGroups.isEmpty, "Closing the panel does not stop the window")
        monitor.processWindowVisible = false
        precondition(monitor.processGroups.isEmpty && monitor.processTrends.isEmpty, "Window closed: nothing is kept")
        let apps = monitor.apps.map(\.cpu)
        try await Task.sleep(for: .milliseconds(2300))
        precondition(monitor.apps.map(\.cpu) == apps, "No more process readings once everything is closed")
        print("OK: Processes window independent of the panel.")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(condition(), "Reading expected within 4 s")
    }
}
