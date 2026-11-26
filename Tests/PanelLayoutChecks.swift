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

        // MacBook Air: no Fans tile. CPU and GPU, then Storage and RAM: two full rows.
        // Real reading without fans here: only the count at launch is forced to 0.
        let fanless = SystemMonitor(fanCount: 0)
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
        print("OK: Mac without fans, CPU/GPU then Storage/RAM, \(fanlessPanel.width) × \(fanlessPanel.height) pt.")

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
