import Darwin
import Foundation

enum ProcessKind: String, CaseIterable, Identifiable, Sendable {
    case app, background, system, simulator
    var id: Self { self }

    var label: String {
        switch self {
        case .app: String(localized: "App")
        case .background: String(localized: "Background")
        case .system: String(localized: "System")
        case .simulator: String(localized: "Simulator")
        }
    }

    var pluralLabel: String {
        switch self {
        case .app: String(localized: "Apps")
        case .background: String(localized: "Background")
        case .system: String(localized: "System")
        case .simulator: String(localized: "Simulators")
        }
    }

    var symbol: String {
        switch self {
        case .app: "macwindow"
        case .background: "moon.zzz"
        case .system: "apple.logo"
        case .simulator: "iphone"
        }
    }
}

/// One row of the Processes window: an app, a tool, a service or a simulator.
struct ProcessGroup: Identifiable, Sendable {
    let id: String
    var name: String
    var kind: ProcessKind
    var bundlePath: String?
    /// Executable, bundle or simulator folder.
    var path: String
    var simulator: SimulatorUsage?
    var cpu: Double = 0
    var gpu: Double = 0
    var memory: UInt64 = 0
    /// From the highest CPU use to the lowest.
    var processes: [ProcessUsage] = []
    /// Start of the oldest process still alive.
    var startedAt: Date?
    /// Every process belongs to the user: they can be ended from here.
    var userOwned = true
}

/// Sorts each process: foreground apps (icon in the Dock), background (menu bar, agents, launched tools,
/// third-party services), Apple system, simulators. The name never decides.
struct ProcessCatalog {
    /// Apple's read-only locations; `/usr/bin` and `/bin` are left out: they hold the tools people run.
    static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/usr/lib/", "/Library/Apple/"]

    private var backgroundBundles: [String: Bool] = [:]
    private var bundleNames: [String: String] = [:]

    /// `foregroundApps`: PIDs of the foreground apps according to AppKit. A widget or a daemon packaged
    /// as a .app is not one of them; nil (checks): only the Info.plist decides.
    mutating func groups(processes: [ProcessUsage], simulators: [SimulatorUsage], foregroundApps: Set<pid_t>? = nil,
                         currentUID: uid_t = getuid()) -> [ProcessGroup] {
        var simulatorOf: [pid_t: Int] = [:]
        for (index, simulator) in simulators.enumerated() {
            for pid in simulator.pids { simulatorOf[pid] = index }
        }

        let foregroundGroups = foregroundApps.map { apps in
            Set(processes.filter { apps.contains($0.id) }.map(\.group))
        }
        var groups: [String: ProcessGroup] = [:]
        for process in processes {
            let key: String
            if let index = simulatorOf[process.id] {
                let simulator = simulators[index]
                key = "simulator:\(simulator.id)"
                if groups[key] == nil {
                    groups[key] = ProcessGroup(id: key, name: simulator.name, kind: .simulator, bundlePath: nil,
                                               path: "\(simulator.deviceSetPath)/\(simulator.id)", simulator: simulator)
                }
            } else {
                key = process.group
                if groups[key] == nil {
                    let bundlePath = key.hasSuffix(".app") ? key : nil
                    let name = bundlePath.map { displayName(forBundle: $0) }
                        ?? (process.path.isEmpty ? process.name : ProcessSampler.executableName(path: process.path))
                    let foreground = foregroundGroups.map { $0.contains(key) }
                    groups[key] = ProcessGroup(id: key, name: name,
                                               kind: kind(path: process.path, bundlePath: bundlePath, uid: process.uid,
                                                          currentUID: currentUID, foreground: foreground),
                                               bundlePath: bundlePath, path: bundlePath ?? process.path)
                }
            }
            guard var group = groups[key] else { continue }
            group.cpu += process.cpu
            group.gpu += process.gpu
            group.memory += process.memory
            group.processes.append(process)
            group.userOwned = group.userOwned && process.uid == currentUID
            if let start = process.startedAt, start < group.startedAt ?? .distantFuture {
                group.startedAt = start
            }
            groups[key] = group
        }
        return groups.values.map { group in
            var group = group
            group.processes.sort { ($0.cpu, $0.gpu, $0.memory, $1.id) > ($1.cpu, $1.gpu, $1.memory, $0.id) }
            return group
        }
    }

    /// `foreground`: AppKit's verdict for this bundle, nil when unknown.
    mutating func kind(path: String, bundlePath: String?, uid: uid_t, currentUID: uid_t, foreground: Bool? = nil) -> ProcessKind {
        let apple = Self.isSystemPath(bundlePath ?? path)
        if let bundlePath {
            // An app with an icon in the Dock, even Apple's (Finder, Notes), stays an app.
            if foreground ?? !isBackgroundBundle(bundlePath) { return .app }
            return apple ? .system : .background
        }
        if path.isEmpty { return uid == currentUID ? .background : .system }
        return apple ? .system : .background
    }

    static func isSystemPath(_ path: String) -> Bool {
        systemPrefixes.contains { path.hasPrefix($0) }
    }

    private mutating func displayName(forBundle path: String) -> String {
        if let cached = bundleNames[path] { return cached }
        var name = FileManager.default.displayName(atPath: path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        bundleNames[path] = name
        return name
    }

    /// Menu bar app or app without an interface (LSUIElement, LSBackgroundOnly).
    private mutating func isBackgroundBundle(_ path: String) -> Bool {
        if let cached = backgroundBundles[path] { return cached }
        let info = NSDictionary(contentsOfFile: "\(path)/Contents/Info.plist")
        let background = ["LSUIElement", "LSBackgroundOnly"].contains { key in
            switch info?[key] {
            case let value as Bool: value
            case let value as NSNumber: value.boolValue
            case let value as String: ["1", "yes", "true"].contains(value.lowercased())
            default: false
            }
        }
        backgroundBundles[path] = background
        return background
    }
}

enum ProcessControl {
    /// SIGTERM lets the process quit cleanly; SIGKILL stops it at once.
    /// Returns nil when the signal was sent (or the process no longer exists).
    static func terminate(_ pid: pid_t, force: Bool) -> String? {
        guard pid > 1, pid != getpid() else { return String(localized: "Siliscope can't end itself from this list: use Quit in the ⋯ menu.") }
        guard kill(pid, force ? SIGKILL : SIGTERM) != 0 else { return nil }
        switch errno {
        case ESRCH: return nil
        case EPERM: return String(localized: "Permission denied: this process belongs to another user.")
        default: return String(cString: strerror(errno))
        }
    }
}
