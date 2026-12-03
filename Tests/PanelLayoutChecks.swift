import AppKit
import SwiftUI

@main
struct PanelLayoutChecks {
    /// Built-in display of the 13-inch MacBook Air (1,470 × 956, menu bar taken off) with room for the popover's arrow.
    static let maximumHeight: CGFloat = 820

    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let monitor = SystemMonitor()
        monitor.panelVisible = true
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(monitor.hasSample && monitor.apps.count >= 6) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(monitor.hasSample, "A real reading is needed to measure the panel")
        monitor.stop()

        // The list never shows more than 6 apps, and its loading state is no taller than a full list.
        let fakeApps = (0..<10).map { index in
            AppUsage(id: "app\(index)", name: "App \(index)", bundlePath: nil,
                     cpu: Double(100 - index * 9), memory: UInt64(10 - index) << 30)
        }
        let emptyList = fittingSize(ProcessListView(apps: [])).height
        let sixApps = fittingSize(ProcessListView(apps: Array(fakeApps.prefix(6)))).height
        let tenApps = fittingSize(ProcessListView(apps: fakeApps)).height
        precondition(abs(tenApps - sixApps) < 0.1, "The panel's list stops at 6 apps")
        precondition(emptyList <= sixApps, "The loading state must not make the panel taller")

        let panel = fittingSize(PanelView(monitor: monitor))
        precondition(abs(panel.width - Metrics.panelWidth) < 0.1, "The panel keeps its width")
        // Height with a full list and no simulator, whatever the real reading found.
        let realSimulators = monitor.simulators ?? []
        let realRows = ProcessListView.maximumRows - SimulatorListView.rowCount(for: realSimulators.count)
        let currentList = fittingSize(ProcessListView(apps: monitor.apps, rowCount: realRows)).height
        let realBlock = realSimulators.isEmpty ? 0
            : fittingSize(SimulatorListView(simulators: realSimulators, monitor: monitor)).height + Metrics.spacing
        let fullHeight = panel.height - currentList - realBlock + sixApps
        precondition(fullHeight <= maximumHeight,
                     "The panel must fit without scrolling: \(fullHeight) pt > \(maximumHeight) pt")
        print("OK: panel \(panel.width) × \(fullHeight) pt with 6 apps (max \(maximumHeight) pt), list capped at 6, loading \(emptyList) pt ≤ \(sixApps) pt.")

        // M6: three core groups, so one more line in "Mac Load". The panel must still fit.
        let threeTiers = ChipInfo(clusters: [.init(name: "Super", cores: 4), .init(name: "Performance", cores: 8),
                                             .init(name: "Efficiency", cores: 6)], cpuCores: 18, gpuCores: 12)
        let m6 = SystemMonitor(chip: threeTiers)
        m6.stop()
        let extraRow = fittingSize(MacLoadView(monitor: m6)).height - fittingSize(MacLoadView(monitor: monitor)).height
        let expectedExtra = CGFloat(threeTiers.clusters.count - monitor.chip.clusters.count) * 10
        precondition(extraRow >= expectedExtra, "One line per core group: \(extraRow) pt more")
        precondition(fullHeight + extraRow <= maximumHeight,
                     "Panel with three core groups too tall: \(fullHeight + extraRow) pt > \(maximumHeight) pt")
        print("OK: three core groups (M6), \(fullHeight + extraRow) pt ≤ \(maximumHeight) pt.")

        // Running simulators: their block takes the place of as many app rows, so the panel still fits.
        let fakeSimulators = (0..<5).map { index in
            SimulatorUsage(id: "SIM\(index)", name: "iPhone 17 Pro Max \(index)", runtime: "iOS 27.0",
                           deviceSetPath: "/tmp", bootedAt: nil, memory: UInt64(index + 2) << 30)
        }
        var blockHeights: [CGFloat] = []
        var tallest: CGFloat = 0
        for count in 1...fakeSimulators.count {
            let block = fittingSize(SimulatorListView(simulators: Array(fakeSimulators.prefix(count)), monitor: monitor))
            precondition(abs(block.width - Metrics.contentWidth) < 0.1, "The simulator block keeps the panel's width")
            let rows = ProcessListView.maximumRows - SimulatorListView.rowCount(for: count)
            let list = fittingSize(ProcessListView(apps: fakeApps, rowCount: rows)).height
            let height = fullHeight - sixApps + list + Metrics.spacing + block.height + max(extraRow, 0)
            precondition(height <= maximumHeight,
                         "Panel with \(count) simulators too tall: \(height) pt > \(maximumHeight) pt")
            blockHeights.append(block.height)
            tallest = max(tallest, height)
        }
        precondition(blockHeights.dropFirst(SimulatorListView.maximumRows).allSatisfy { abs($0 - blockHeights[2]) < 0.1 },
                      "The simulator block stops at \(SimulatorListView.maximumRows) rows")
        print("OK: 1 to 5 simulators, \(tallest) pt ≤ \(maximumHeight) pt, block capped at \(SimulatorListView.maximumRows) rows.")

        // MacBook Air: the Throttling tile in place of the Fans tile, same rows.
        // Real reading without fans here: only the count at launch is forced to 0.
        // Its own defaults: the menu bar styles tried below are not saved anywhere.
        let fanlessSuite = "PanelLayoutChecks.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: fanlessSuite) }
        let fanless = SystemMonitor(defaults: UserDefaults(suiteName: fanlessSuite)!, fanCount: 0)
        fanless.panelVisible = true
        let fanlessDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !fanless.hasSample && ContinuousClock.now < fanlessDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        fanless.stop()
        precondition(monitor.hasFans == (monitor.fanCount > 0))
        let fanlessPanel = fittingSize(PanelView(monitor: fanless))
        precondition(abs(fanlessPanel.width - Metrics.panelWidth) < 0.1, "Without fans, the panel keeps its width")
        precondition(fanlessPanel.height <= panel.height + 0.1, "Without fans, the panel is no taller")
        print("OK: Mac without fans, CPU/RAM/GPU then Storage/Throttling, \(fanlessPanel.width) × \(fanlessPanel.height) pt.")

        // Throttling tile at every level, with every line it can show: same size as the other tiles.
        let tileSize = fittingSize(FanTile(monitor: monitor))
        let cool = DomainEvidence(clockMHz: 1200, activity: 0.2, fullLoadMHz: 3680, temperature: 48)
        let busy = DomainEvidence(clockMHz: 2944, activity: 1, fullLoadMHz: 3680, temperature: 97)
        var slowed = busy
        slowed.slowed = true
        let slowedGPU = DomainEvidence(clockMHz: 1240, activity: 1, fullLoadMHz: 1620, temperature: 98, slowed: true)
        let levels: [(String, ThrottlingSnapshot)] = [
            ("nominal", ThrottlingSnapshot(pressure: .nominal, cpu: cool)),
            ("moderate", ThrottlingSnapshot(pressure: .moderate, cpu: busy)),
            ("heavy", ThrottlingSnapshot(pressure: .heavy, cpu: slowed, episode: 245, sessionTotal: 730)),
            ("measured", ThrottlingSnapshot(pressure: .nominal, cpu: slowed, gpu: slowedGPU, gpuThermalLimit: 1,
                                            episode: 30, sessionTotal: 30)),
            ("gpu", ThrottlingSnapshot(pressure: .nominal, cpu: cool, gpu: slowedGPU, gpuThermalLimit: 1, episode: 4)),
            ("trapping", ThrottlingSnapshot(pressure: .trapping, lowPowerModeEnabled: true, episode: 3725, sessionTotal: 3725)),
            ("unreadable", ThrottlingSnapshot())
        ]
        for (name, snapshot) in levels {
            let tile = ThrottlingTile(throttling: snapshot, hasSample: true, coreTitle: "CPU performance")
            let size = fittingSize(tile)
            precondition(abs(size.height - tileSize.height) < 0.1, "Throttling tile (\(name)) as tall as the Fans tile")
            if CommandLine.arguments.contains("--render") {
                try render(tile.frame(width: (Metrics.contentWidth - Metrics.spacing) / 2), height: size.height,
                           to: "build/throttling-\(name).png")
            }
        }
        print("OK: Throttling tile at \(levels.count) states, \(tileSize.height) pt like the Fans tile.")

        // Menu bar: the throttling mark never changes a style's width.
        for style in MenuBarStyle.allCases {
            fanless.menuBarStyle = style
            // No asset catalog in the checks: the plain icon style has no image, its glyph is 18 × 18 pt.
            let plain = MenuBarRenderer.image(for: fanless, throttled: false)?.size ?? (style == .icon ? NSSize(width: 18, height: 18) : nil)
            let marked = MenuBarRenderer.image(for: fanless, throttled: true)?.size
            precondition(plain != nil && plain == marked, "\(style): the throttling mark keeps the width")
            if CommandLine.arguments.contains("--render"), let image = MenuBarRenderer.image(for: fanless, throttled: true) {
                try write(image, to: "build/menubar-throttled-\(style.rawValue).png")
            }
        }
        precondition(!MenuBarRenderer.showsThrottling(fanless), "Readings stopped: no mark")
        print("OK: menu bar styles keep their width with the throttling mark.")

        if CommandLine.arguments.contains("--render") {
            try render(PanelView(monitor: monitor), height: panel.height, to: "build/panel-preview.png")
            try render(MacLoadView(monitor: monitor), height: fittingSize(MacLoadView(monitor: monitor)).height,
                       to: "build/load-preview.png")
            try render(MacLoadView(monitor: m6), height: fittingSize(MacLoadView(monitor: m6)).height,
                       to: "build/load-preview-m6.png")
            try render(PanelView(monitor: fanless), height: fanlessPanel.height, to: "build/panel-preview-fanless.png")
            for (count, path) in [(2, "build/simulators-preview.png"), (5, "build/simulators-preview-more.png")] {
                let block = SimulatorListView(simulators: Array(fakeSimulators.prefix(count)), monitor: monitor)
                try render(block, height: fittingSize(block).height, to: path)
            }
        }
    }

    @MainActor
    private static func write(_ image: NSImage, to path: String) throws {
        let size = NSSize(width: image.size.width * 4, height: image.size.height * 4)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        print("Preview: \(path)")
    }

    @MainActor
    private static func fittingSize(_ view: some View) -> NSSize {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        return host.fittingSize
    }

    @MainActor
    private static func render(_ view: some View, height: CGFloat, to path: String) throws {
        let renderer = ImageRenderer(content: view
            .frame(height: height, alignment: .top)
            .clipped()
            .environment(\.colorScheme, .light)
            .background(Color.white))
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else { fatalError("Could not render") }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Could not make a PNG") }
        try png.write(to: URL(fileURLWithPath: path))
        print("Preview: \(path)")
    }
}
