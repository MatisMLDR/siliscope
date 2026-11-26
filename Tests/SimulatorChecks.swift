import AppKit
import Foundation

/// Standalone check: simulator identity, Metal host attribution, real reading.
/// `--require-booted` needs a running simulator; `--shutdown <UDID>` shuts that simulator down through simctl.
@main
struct SimulatorChecks {
    static func main() async throws {
        let devices = "/Users/me/Library/Developer/CoreSimulator/Devices"
        let udid = "0B5E6C1A-2D3F-4A4B-9C8D-7E6F5A4B3C2D"
        precondition(SimulatorSampler.deviceDirectory(arguments: [
            "launchd_sim", "\(devices)/\(udid)/data/var/run/launchd_bootstrap.plist", "HOME=/Users/me",
        ]) == "\(devices)/\(udid)", "Simulator folder read from launchd_sim's arguments")
        precondition(SimulatorSampler.deviceDirectory(arguments: ["launchd_sim", "/tmp/data/var/run/x.plist"]) == nil,
                     "A folder without a UDID is not a simulator")

        precondition(SimulatorSampler.runtimeLabel("com.apple.CoreSimulator.SimRuntime.iOS-27-0") == "iOS 27.0")
        precondition(SimulatorSampler.runtimeLabel("com.apple.CoreSimulator.SimRuntime.watchOS-11-2") == "watchOS 11.2")
        precondition(SimulatorSampler.runtimeLabel("unknown") == nil)

        let names = ["iPhone 18 Pro", "Press-iPhone18Pro", "iPhone 18"]
        precondition(SimulatorSampler.metalHostOwner(processName: "SimMetalHost (iPhone 18 Pro: def", deviceNames: names) == 0,
                     "Full name followed by \":\"")
        precondition(SimulatorSampler.metalHostOwner(processName: "SimMetalHost (Press-iPhone18Pro", deviceNames: names) == 1,
                     "Name cut at 32 characters by the kernel")
        precondition(SimulatorSampler.metalHostOwner(processName: "SimMetalHost (iPhone 18: ren", deviceNames: names) == 2,
                     "A name that prefixes another is not mixed up")
        precondition(SimulatorSampler.metalHostOwner(processName: "SimMetalHost (iPhone", deviceNames: names) == nil,
                     "Ambiguous attribution ignored")
        precondition(SimulatorSampler.metalHostOwner(processName: "SimRenderServer", deviceNames: names) == nil)

        let bundle = "\(devices)/\(udid)/data/Containers/Bundle/Application/5C4D3E2F-1A0B-4C9D-8E7F-6A5B4C3D2E1F"
        precondition(SimulatorSampler.installedAppName(path: "\(bundle)/MyApp.app/MyApp") == "MyApp")
        precondition(SimulatorSampler.installedAppName(path: "\(bundle)/MyApp.app/PlugIns/MyAppWidget.appex/MyAppWidget") == "MyApp",
                     "An extension counts for its app")
        precondition(SimulatorSampler.installedAppName(path: "/Library/Developer/CoreSimulator/Volumes/iOS/RuntimeRoot/Applications/Spotlight.app/Spotlight") == nil,
                     "iOS system apps are ignored")
        print("OK: identity, iOS version, Metal hosts and installed apps.")

        let symbols = [("iPhone 18 Pro", "iOS 27.0", "iphone"), ("iPad Air 13-inch (M4)", "iOS 27.0", "ipad"),
                       ("Apple Watch Ultra 3", "watchOS 13.0", "applewatch"), ("Apple TV 4K", "tvOS 27.0", "appletv"),
                       ("Apple Vision Pro", "xrOS 27.0", "visionpro"), ("Apple Vision Pro", "visionOS 27.0", "visionpro")]
        for (name, runtime, expected) in symbols {
            let device = SimulatorUsage(id: udid, name: name, runtime: runtime, deviceSetPath: devices, bootedAt: nil)
            precondition(device.symbol == expected, "\(name) [\(runtime)] → \(device.symbol), expected \(expected)")
            precondition(NSImage(systemSymbolName: expected, accessibilityDescription: nil) != nil, "SF Symbol \(expected) exists")
        }
        precondition(SimulatorUsage(id: udid, name: "Simulator 0B5E6C1A", runtime: nil, deviceSetPath: devices, bootedAt: nil).symbol == "iphone",
                     "Unreadable device.plist: generic iPhone")
        print("OK: device symbols.")

        let tools = "/Library/Developer/CommandLineTools"
        let xcode = "/Applications/Xcode.app/Contents/Developer"
        let hasSimctl: (String) -> Bool = { $0 == xcode }
        precondition(SimulatorControl.developerDirectoryOverride(selected: tools, installedXcode: xcode, hasSimctl: hasSimctl) == xcode,
                     "Command Line Tools selected: go through Xcode")
        precondition(SimulatorControl.developerDirectoryOverride(selected: xcode, installedXcode: xcode, hasSimctl: hasSimctl) == nil,
                     "A valid selection is kept")
        precondition(SimulatorControl.developerDirectoryOverride(selected: nil, installedXcode: xcode, hasSimctl: hasSimctl) == xcode,
                     "No selection: go through Xcode")
        precondition(SimulatorControl.developerDirectoryOverride(selected: tools, installedXcode: nil, hasSimctl: hasSimctl) == nil,
                     "No Xcode: let xcrun report the error")
        print("OK: developer folder chosen for simctl.")

        var sampler = SimulatorSampler()
        _ = sampler.sample()
        try await Task.sleep(for: .seconds(2))
        let simulators = sampler.sample()
        for simulator in simulators {
            print("\(simulator.name) [\(simulator.runtime ?? "?")] \(Fmt.bytes(simulator.memory)), CPU \(Fmt.corePercent(simulator.cpu)), \(simulator.processCount) processes, running for \(simulator.bootedAt.map { Fmt.uptime(Date.now.timeIntervalSince($0)) } ?? "?"), apps: \(simulator.apps)")
            precondition(simulator.memory > 0 && simulator.processCount > 1, "Memory read over the whole simulator tree")
            precondition(FileManager.default.fileExists(atPath: "\(simulator.deviceSetPath)/\(simulator.id)/device.plist"), "Simulator set found")
        }
        if CommandLine.arguments.contains("--require-booted") {
            precondition(!simulators.isEmpty, "At least one running simulator expected")
        }
        print("OK: \(simulators.count) simulator(s) read.")

        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--shutdown"), arguments.indices.contains(flag + 1) {
            guard let target = simulators.first(where: { $0.id == arguments[flag + 1] }) else {
                preconditionFailure("Simulator \(arguments[flag + 1]) not found among the running simulators")
            }
            if let failure = await SimulatorControl.shutDown(target) { preconditionFailure("simctl: \(failure)") }
            precondition(!sampler.sample().contains { $0.id == target.id }, "Simulator gone from the reading after shutdown")
            let again = await SimulatorControl.shutDown(target)
            precondition(again == nil, "Shutting down a simulator already shut down is not an error")
            print("OK: \(target.name) shut down through simctl.")
        }
    }
}
