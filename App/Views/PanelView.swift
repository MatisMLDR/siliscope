import SwiftUI

struct PanelView: View {
    let monitor: SystemMonitor
    var openProcesses: @MainActor () -> Void = {}
    var openHistory: @MainActor (HistoryMetric?) -> Void = { _ in }

    var body: some View {
        let simulators = monitor.simulators ?? []
        GlassEffectContainer(spacing: Metrics.spacing) {
            VStack(spacing: Metrics.spacing) {
                HeaderBar(monitor: monitor, openProcesses: openProcesses, openHistory: openHistory)
                tiles
                statusBanner
                if !simulators.isEmpty {
                    SimulatorListView(simulators: simulators, monitor: monitor, openProcesses: openProcesses)
                }
                // One app less per simulator row: the panel keeps its height (PanelLayoutChecks).
                ProcessListView(apps: monitor.apps,
                                rowCount: ProcessListView.maximumRows - SimulatorListView.rowCount(for: simulators.count),
                                percentScale: monitor.percentScale,
                                cpuCores: monitor.chip.cpuCores,
                                gpuCores: monitor.chip.gpuCores,
                                openProcesses: openProcesses)
                MacLoadView(monitor: monitor)
            }
        }
        .padding(Metrics.panelPadding)
        .frame(width: Metrics.panelWidth)
        // The content stays anchored at the top while the popover resizes.
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// CPU, RAM, GPU, then Storage and Fans. Without fans (MacBook Air), Throttling in place of Fans:
    /// heat slows these Macs down instead of spinning anything up.
    private var tiles: some View {
        VStack(spacing: Metrics.spacing) {
            HStack(spacing: Metrics.spacing) {
                cpuTile.clickableTile { openHistory(.cpu) }
                ramTile.clickableTile { openHistory(.memory) }
                gpuTile.clickableTile { openHistory(.gpu) }
            }
            HStack(spacing: Metrics.spacing) {
                storageTile.clickableTile { openHistory(.storage) }
                if monitor.hasFans {
                    FanTile(monitor: monitor).clickableTile { openHistory(.fans) }
                } else {
                    ThrottlingTile(throttling: monitor.throttling, hasSample: monitor.hasSample,
                                   coreTitle: monitor.chip.clusters.first?.title ?? "CPU")
                        .clickableTile { openHistory(nil) }
                }
            }
        }
    }

    private var cpuTile: some View {
        MetricTile(
            title: "CPU",
            symbol: "cpu",
            value: monitor.hasSample ? Fmt.percent(monitor.cpu.total, scale: cpuScale) : "—",
            caption: monitor.hasSample ? String(localized: "avg. \(Fmt.percent(average(monitor.cpuHistory), scale: cpuScale))") : String(localized: "measuring"),
            gauge: .history(monitor.cpuHistory),
            level: LoadLevel(fraction: monitor.cpu.total),
            footnote: temperatureFootnote("CPU", monitor.temperatures.cpu)
        )
    }

    private var ramTile: some View {
        MetricTile(
            title: "RAM",
            symbol: "memorychip",
            value: monitor.hasSample ? Fmt.bytes(monitor.memory.used) : "—",
            caption: monitor.hasSample ? String(localized: "of \(Fmt.wholeGigabytes(monitor.memory.total))") : String(localized: "measuring"),
            gauge: .history(monitor.memoryHistory),
            level: LoadLevel(pressure: monitor.memory.pressure),
            footnote: monitor.hasSample ? .init(text: "Swap \(Fmt.bytes(monitor.memory.swapUsed))",
                                                symbol: "arrow.left.arrow.right",
                                                help: String(localized: "Memory moved to the SSD when RAM runs out")) : nil
        )
    }

    private var gpuTile: some View {
        MetricTile(
            title: "GPU",
            symbol: "display",
            value: monitor.hasSample ? monitor.gpu.map { Fmt.percent($0, scale: gpuScale) } ?? "—" : "—",
            caption: !monitor.hasSample ? String(localized: "measuring") : monitor.gpu == nil ? String(localized: "unavailable") : String(localized: "avg. \(Fmt.percent(average(monitor.gpuHistory), scale: gpuScale))"),
            gauge: .history(monitor.gpuHistory),
            level: LoadLevel(fraction: monitor.gpu ?? 0),
            footnote: temperatureFootnote("GPU", monitor.temperatures.gpu)
        )
    }

    private var cpuScale: Int { monitor.percentScale.factor(cores: monitor.chip.cpuCores) }
    private var gpuScale: Int { monitor.percentScale.factor(cores: monitor.chip.gpuCores) }

    private var storageTile: some View {
        let storage = monitor.storage
        return MetricTile(
            title: String(localized: "Storage"),
            symbol: "internaldrive",
            value: storage.map { Fmt.storage($0.used) } ?? "—",
            caption: storage.map { String(localized: "of \(Fmt.storage($0.total))") } ?? (monitor.hasSample ? String(localized: "unavailable") : String(localized: "measuring")),
            gauge: .fill(storage?.fraction ?? 0),
            level: LoadLevel(storageFraction: storage?.fraction ?? 0),
            footnote: storage.map { .init(text: String(localized: "\(Fmt.storage($0.available)) free"), symbol: "checkmark.circle",
                                          help: String(localized: "Space available on the startup disk, purgeable space included (as in Finder)")) }
        )
    }

    private func temperatureFootnote(_ title: String, _ temperature: Double?) -> MetricTile.Footnote {
        .init(text: Fmt.temperature(temperature), symbol: "thermometer.medium",
              help: String(localized: "\(title) temperature: the average of the available sensors, or one representative sensor."))
    }

    private var statusBanner: some View {
        Text(statusMessage)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .glassEffect(.regular, in: .capsule)
    }

    private var statusMessage: String {
        guard monitor.hasSample else { return String(localized: "Measuring…") }
        // The detailed pressure: ProcessInfo.thermalState puts Moderate and Heavy together, and can stay stuck.
        switch monitor.throttling.pressure {
        case .sleeping: return String(localized: "Critical thermal pressure")
        case .trapping: return String(localized: "Very high thermal pressure")
        case .heavy: return String(localized: "Performance reduced by heat")
        case .nominal, .moderate: break
        case nil:
            switch monitor.temperatures.condition {
            case .critical: return String(localized: "Critical thermal pressure")
            case .serious: return String(localized: "Very high thermal pressure")
            default: break
            }
        }
        if let top = monitor.topCPUApp, top.cpu >= 80 {
            return String(localized: "\(top.name) is using a lot of CPU")
        }
        switch monitor.memory.pressure {
        case .critical: return String(localized: "Memory is full")
        case .warning: return String(localized: "Memory under pressure")
        case .normal: break
        }
        if let storage = monitor.storage, storage.fraction >= 0.95 {
            return String(localized: "Storage almost full")
        }
        if monitor.cpu.total >= 0.85 {
            return String(localized: "Processor under heavy load")
        }
        // Running simulators have their own list under this line.
        return String(localized: "No app is hogging resources")
    }

    private func average(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
