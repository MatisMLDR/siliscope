import AppKit
import Observation
import SwiftUI

/// Selection state shared between `AppDelegate` (tile clicks) and `HistoryView`.
@MainActor
@Observable
final class HistoryWindowState {
    var selection: HistoryMetric?
    var range: HistoryRange = .oneHour
}

/// History window: interactive Canvas-rendered time series for CPU, RAM, GPU, Fans and Storage.
/// Observes only `monitor.historyRevision`, which updates solely while this window is visible.
struct HistoryView: View {
    let monitor: SystemMonitor
    @Bindable var state: HistoryWindowState
    @State private var storageZoomed = true
    @State private var confirmClear = false

    private var availableMetrics: [HistoryMetric] {
        monitor.hasFans ? HistoryMetric.allCases : HistoryMetric.allCases.filter { $0 != .fans }
    }

    var body: some View {
        // Explicit observation token: stays completely dormant while the History window is closed.
        let _ = monitor.historyRevision
        let now = Date.now.timeIntervalSince1970
        let rawPoints = monitor.historyStore.points(for: state.range, now: now)
        let start = now - state.range.duration
        let domain = start...now

        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if rawPoints.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Group {
                        if let metric = state.selection {
                            detailView(for: metric, rawPoints: rawPoints, domain: domain)
                        } else {
                            overviewGrid(rawPoints: rawPoints, domain: domain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
            }
            footer
        }
        .padding(20)
        .frame(minWidth: 820, maxWidth: .infinity, minHeight: 580, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            String(localized: "Clear recorded history?"),
            isPresented: $confirmClear
        ) {
            Button("Clear History", role: .destructive) { monitor.clearHistory() }
        } message: {
            Text("All saved CPU, RAM, GPU, fan and storage history will be removed.")
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            metricBar
            Spacer(minLength: 8)
            rangeBar
            Button {
                confirmClear = true
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .disabled(monitor.historyStore.totalStoredPoints == 0)
            .help("Clear recorded history")
            .accessibilityLabel("Clear recorded history")
        }
    }

    /// Proportional pill bar: each item takes only its own text width instead of stretching every
    /// segment to the widest French label ("Vue d’ensemble" / "Ventilateurs").
    private var metricBar: some View {
        HStack(spacing: 2) {
            pillButton(title: String(localized: "Overview"), selected: state.selection == nil) {
                state.selection = nil
            }
            ForEach(availableMetrics) { metric in
                pillButton(title: metric.label, selected: state.selection == metric) {
                    state.selection = metric
                }
            }
        }
        .padding(3)
        .background(.quaternary.opacity(0.5), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Metric")
    }

    private var rangeBar: some View {
        HStack(spacing: 2) {
            ForEach(HistoryRange.allCases) { range in
                pillButton(title: range.label, selected: state.range == range) {
                    state.range = range
                }
            }
        }
        .padding(3)
        .background(.quaternary.opacity(0.5), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Range")
    }

    private func pillButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(selected ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            String(localized: "No History Yet"),
            systemImage: "chart.xyaxis.line",
            description: Text(
                monitor.backgroundRefreshEnabled || monitor.menuBarStyle.showsReadings
                    ? String(localized: "Siliscope is recording system stats. Curves will appear here after the first readings.")
                    : String(localized: "Background refresh is off. Enable it in the ⋯ menu to record history while the panel is closed.")
            )
        )
    }

    // MARK: - Overview Grid

    private func overviewGrid(rawPoints: [HistoryPoint], domain: ClosedRange<TimeInterval>) -> some View {
        // Overview cards are compact: 180 horizontal buckets keeps GPU path work tiny.
        let points = HistoryStore.downsample(rawPoints, maxPoints: 180, gapThreshold: state.range.gapThreshold)
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                overviewCard(metric: .cpu, points: points, rawPoints: rawPoints, domain: domain)
                overviewCard(metric: .memory, points: points, rawPoints: rawPoints, domain: domain)
            }
            if monitor.hasFans {
                HStack(spacing: 12) {
                    overviewCard(metric: .gpu, points: points, rawPoints: rawPoints, domain: domain)
                    overviewCard(metric: .fans, points: points, rawPoints: rawPoints, domain: domain)
                }
                overviewCard(metric: .storage, points: points, rawPoints: rawPoints, domain: domain)
            } else {
                HStack(spacing: 12) {
                    overviewCard(metric: .gpu, points: points, rawPoints: rawPoints, domain: domain)
                    overviewCard(metric: .storage, points: points, rawPoints: rawPoints, domain: domain)
                }
            }
        }
    }

    private func overviewCard(
        metric: HistoryMetric,
        points: [HistoryPoint],
        rawPoints: [HistoryPoint],
        domain: ClosedRange<TimeInterval>
    ) -> some View {
        let series = buildSeries(for: metric, from: points, zoomedStorage: true)
        let summary = summaryLine(for: metric, rawPoints: rawPoints)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                state.selection = metric
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label(metric.label, systemImage: metric.symbol)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 4)
                    Text(summary.primary)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                    if let secondary = summary.secondary {
                        Text(secondary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            HistoryChartView(
                series: series,
                timeDomain: domain,
                range: state.range,
                height: 118,
                compact: true
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
    }

    // MARK: - Detail View

    private func detailView(
        for metric: HistoryMetric,
        rawPoints: [HistoryPoint],
        domain: ClosedRange<TimeInterval>
    ) -> some View {
        let points = HistoryStore.downsample(rawPoints, maxPoints: 300, gapThreshold: state.range.gapThreshold)
        let primarySeries = buildSeries(for: metric, from: points, zoomedStorage: storageZoomed)
        let cards = detailCards(for: metric, rawPoints: rawPoints)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(cards) { card in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(card.title, systemImage: card.symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(card.value)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if let subtitle = card.subtitle {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.42), in: .rect(cornerRadius: 10))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(primarySeries.title, systemImage: metric.symbol)
                        .font(.callout.weight(.semibold))
                    Spacer()
                    if metric == .storage {
                        Picker("Scale", selection: $storageZoomed) {
                            Text("Zoom").tag(true)
                            Text("0–100%").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    } else if primarySeries.hasPeaks {
                        HStack(spacing: 6) {
                            Circle().fill(primarySeries.color).frame(width: 6, height: 6)
                            Text("Average").font(.caption2).foregroundStyle(.secondary)
                            Circle().fill(primarySeries.color.opacity(0.35)).frame(width: 6, height: 6)
                            Text("Peak").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                HistoryChartView(
                    series: primarySeries,
                    timeDomain: domain,
                    range: state.range,
                    height: 250,
                    compact: false
                )
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))

            if let secondary = secondarySeries(for: metric, from: points) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(secondary.title, systemImage: secondary.symbol)
                        .font(.callout.weight(.semibold))
                    HistoryChartView(
                        series: secondary,
                        timeDomain: domain,
                        range: state.range,
                        height: 136,
                        compact: false
                    )
                }
                .padding(14)
                .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        let cadenceText: String
        if monitor.menuBarStyle.showsReadings {
            cadenceText = String(localized: "Recorded every 2 s in the background and while open · Kept for up to 7 days.")
        } else if monitor.backgroundRefreshEnabled {
            cadenceText = String(localized: "Recorded every 10 s in the background, every 2 s while open · Kept for up to 7 days.")
        } else {
            cadenceText = String(localized: "Background refresh is off: recorded only while the panel or this window is open.")
        }
        return HStack {
            Text(cadenceText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let oldest = monitor.historyStore.oldestTimestamp {
                let span = max(0, Date.now.timeIntervalSince1970 - oldest)
                Text(String(localized: "Span: \(Fmt.observedDuration(span))"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Series Construction

    private var cpuScale: Int { monitor.percentScale.factor(cores: monitor.chip.cpuCores) }
    private var gpuScale: Int { monitor.percentScale.factor(cores: monitor.chip.gpuCores) }

    private func buildSeries(for metric: HistoryMetric, from points: [HistoryPoint], zoomedStorage: Bool) -> ChartSeries {
        switch metric {
        case .cpu:
            let scale = cpuScale
            let samples = points.map { point in
                ChartSample(
                    timestamp: point.timestamp,
                    value: Double(point.cpu),
                    peak: Double(point.cpuPeak),
                    detail: cpuDetail(point, scale: scale)
                )
            }
            return ChartSeries(
                title: String(localized: "CPU Usage"),
                symbol: "cpu",
                color: .blue,
                samples: samples,
                yDomain: 0...1,
                yAxisLabel: { Fmt.percent($0, scale: scale) },
                hasPeaks: state.range != .fifteenMinutes && state.range != .oneHour
            )

        case .memory:
            let totalBytes = points.last?.memoryTotalBytes ?? monitor.memory.total
            let samples = points.map { point in
                ChartSample(
                    timestamp: point.timestamp,
                    value: Double(point.memoryFraction),
                    peak: nil,
                    detail: "\(Fmt.bytes(point.memoryUsedBytes)) (\(Fmt.percent(Double(point.memoryFraction)))) · Swap \(Fmt.bytes(point.swapUsedBytes))"
                )
            }
            return ChartSeries(
                title: String(localized: "Memory Usage"),
                symbol: "memorychip",
                color: .purple,
                samples: samples,
                yDomain: 0...1,
                yAxisLabel: { totalBytes > 0 ? Fmt.bytes(UInt64(Double(totalBytes) * $0)) : Fmt.percent($0) },
                hasPeaks: false
            )

        case .gpu:
            let scale = gpuScale
            let samples = points.compactMap { point -> ChartSample? in
                guard let gpu = point.gpuValue else { return nil }
                let peak = point.gpuPeakValue
                var parts = ["GPU \(Fmt.percent(gpu, scale: scale))"]
                if let temp = point.gpuTempValue { parts.append(Fmt.temperature(temp)) }
                return ChartSample(
                    timestamp: point.timestamp,
                    value: gpu,
                    peak: peak,
                    detail: parts.joined(separator: " · ")
                )
            }
            return ChartSeries(
                title: String(localized: "GPU Usage"),
                symbol: "display",
                color: .teal,
                samples: samples,
                yDomain: 0...1,
                yAxisLabel: { Fmt.percent($0, scale: scale) },
                hasPeaks: state.range != .fifteenMinutes && state.range != .oneHour
            )

        case .fans:
            let samples = points.compactMap { point -> ChartSample? in
                guard let rpm = point.fanRPMValue else { return nil }
                let pct = point.fanFractionValue.map { " (\(Fmt.percent($0)))" } ?? ""
                let detail = rpm < 1
                    ? String(localized: "Stopped")
                    : String(localized: "\(Fmt.rpm(rpm)) rpm") + pct
                return ChartSample(timestamp: point.timestamp, value: rpm, peak: nil, detail: detail)
            }
            let declaredMax = monitor.fans.compactMap(\.maximumRPM).max() ?? 0
            let observedMax = samples.map(\.value).max() ?? 0
            let ceiling = max(declaredMax, observedMax * 1.15, 1000)
            return ChartSeries(
                title: String(localized: "Fan Speed"),
                symbol: "fan",
                color: .cyan,
                samples: samples,
                yDomain: 0...ceiling,
                yAxisLabel: { Fmt.rpm($0) },
                hasPeaks: false
            )

        case .storage:
            let samples = points.compactMap { point -> ChartSample? in
                guard let used = point.storageUsedBytes, let total = point.storageTotalBytes, total > 0 else { return nil }
                let free = total > used ? total - used : 0
                let detail = String(localized: "\(Fmt.storage(used)) used · \(Fmt.storage(free)) free")
                return ChartSample(timestamp: point.timestamp, value: Double(used), peak: nil, detail: detail)
            }
            let total = Double(points.last?.storageTotalBytes ?? monitor.storage?.total ?? 1)
            let yDomain: ClosedRange<Double>
            if zoomedStorage, let lo = samples.map(\.value).min(), let hi = samples.map(\.value).max() {
                let spread = max(hi - lo, max(total * 0.01, 2e9))
                let pad = spread * 0.25
                let minY = max(0, lo - pad)
                let maxY = min(total, max(minY + 1e9, hi + pad))
                yDomain = minY...maxY
            } else {
                yDomain = 0...max(total, 1)
            }
            return ChartSeries(
                title: String(localized: "Storage Used"),
                symbol: "internaldrive",
                color: .indigo,
                samples: samples,
                yDomain: yDomain,
                yAxisLabel: { Fmt.storage(UInt64(max(0, $0))) },
                hasPeaks: false
            )
        }
    }

    private func secondarySeries(for metric: HistoryMetric, from points: [HistoryPoint]) -> ChartSeries? {
        switch metric {
        case .cpu:
            let samples = points.compactMap { point -> ChartSample? in
                guard let temp = point.cpuTempValue else { return nil }
                return ChartSample(timestamp: point.timestamp, value: temp, peak: nil, detail: "CPU \(Fmt.temperature(temp))")
            }
            guard !samples.isEmpty else { return nil }
            let hi = max(105, (samples.map(\.value).max() ?? 90) + 5)
            return ChartSeries(
                title: String(localized: "CPU Temperature"),
                symbol: "thermometer.medium",
                color: .orange,
                samples: samples,
                yDomain: 20...hi,
                yAxisLabel: { "\(Int($0.rounded())) °C" },
                hasPeaks: false
            )

        case .gpu:
            let samples = points.compactMap { point -> ChartSample? in
                guard let temp = point.gpuTempValue else { return nil }
                return ChartSample(timestamp: point.timestamp, value: temp, peak: nil, detail: "GPU \(Fmt.temperature(temp))")
            }
            guard !samples.isEmpty else { return nil }
            let hi = max(105, (samples.map(\.value).max() ?? 90) + 5)
            return ChartSeries(
                title: String(localized: "GPU Temperature"),
                symbol: "thermometer.medium",
                color: .orange,
                samples: samples,
                yDomain: 20...hi,
                yAxisLabel: { "\(Int($0.rounded())) °C" },
                hasPeaks: false
            )

        case .memory:
            let samples = points.map { point in
                let bytes = point.swapUsedBytes
                return ChartSample(timestamp: point.timestamp, value: Double(bytes), peak: nil, detail: "Swap \(Fmt.bytes(bytes))")
            }
            let maxSwap = samples.map(\.value).max() ?? 0
            let ceiling = max(maxSwap * 1.2, 512 * 1024 * 1024)
            return ChartSeries(
                title: String(localized: "Swap Used"),
                symbol: "arrow.left.arrow.right",
                color: .orange,
                samples: samples,
                yDomain: 0...ceiling,
                yAxisLabel: { Fmt.bytes(UInt64(max(0, $0))) },
                hasPeaks: false
            )

        case .fans:
            let samples = points.compactMap { point -> ChartSample? in
                let temp = [point.cpuTempValue, point.gpuTempValue].compactMap { $0 }.max()
                guard let temp else { return nil }
                var parts: [String] = []
                if let cpu = point.cpuTempValue { parts.append("CPU \(Fmt.temperature(cpu))") }
                if let gpu = point.gpuTempValue { parts.append("GPU \(Fmt.temperature(gpu))") }
                return ChartSample(timestamp: point.timestamp, value: temp, peak: nil, detail: parts.joined(separator: " · "))
            }
            guard !samples.isEmpty else { return nil }
            let hi = max(105, (samples.map(\.value).max() ?? 90) + 5)
            return ChartSeries(
                title: String(localized: "Chip Temperature"),
                symbol: "thermometer.medium",
                color: .orange,
                samples: samples,
                yDomain: 20...hi,
                yAxisLabel: { "\(Int($0.rounded())) °C" },
                hasPeaks: false
            )

        case .storage:
            return nil
        }
    }

    private func cpuDetail(_ point: HistoryPoint, scale: Int) -> String {
        var parts = [
            "CPU \(Fmt.percent(Double(point.cpu), scale: scale))",
            String(localized: "user \(Fmt.percent(Double(point.cpuUser), scale: scale))"),
            String(localized: "sys \(Fmt.percent(Double(point.cpuSystem), scale: scale))")
        ]
        if let temp = point.cpuTempValue { parts.append(Fmt.temperature(temp)) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Summary Metrics

    private struct StatCard: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let value: String
        let subtitle: String?
    }

    private func summaryLine(for metric: HistoryMetric, rawPoints: [HistoryPoint]) -> (primary: String, secondary: String?) {
        guard let latest = rawPoints.last else { return ("—", nil) }
        switch metric {
        case .cpu:
            let avg = rawPoints.reduce(0.0) { $0 + Double($1.cpu) } / Double(rawPoints.count)
            let peak = rawPoints.map { Double($0.cpuPeak) }.max() ?? 0
            return (
                Fmt.percent(Double(latest.cpu), scale: cpuScale),
                String(localized: "avg. \(Fmt.percent(avg, scale: cpuScale)) · max \(Fmt.percent(peak, scale: cpuScale))")
            )
        case .memory:
            let peak = rawPoints.map(\.memoryUsedBytes).max() ?? 0
            return (
                Fmt.bytes(latest.memoryUsedBytes),
                String(localized: "of \(Fmt.wholeGigabytes(latest.memoryTotalBytes)) · max \(Fmt.bytes(peak))")
            )
        case .gpu:
            let values = rawPoints.compactMap(\.gpuValue)
            guard let last = values.last else { return ("—", String(localized: "unavailable")) }
            let avg = values.reduce(0, +) / Double(values.count)
            let peak = rawPoints.compactMap(\.gpuPeakValue).max() ?? last
            return (
                Fmt.percent(last, scale: gpuScale),
                String(localized: "avg. \(Fmt.percent(avg, scale: gpuScale)) · max \(Fmt.percent(peak, scale: gpuScale))")
            )
        case .fans:
            let rpms = rawPoints.compactMap(\.fanRPMValue)
            guard let last = rpms.last else { return ("—", String(localized: "unavailable")) }
            let peak = rpms.max() ?? 0
            let current = last < 1 ? String(localized: "Stopped") : String(localized: "\(Fmt.rpm(last)) rpm")
            let peakLabel = peak < 1 ? String(localized: "idle") : String(localized: "max \(Fmt.rpm(peak)) rpm")
            return (current, peakLabel)
        case .storage:
            let valid = rawPoints.compactMap { point -> (used: UInt64, total: UInt64)? in
                guard let u = point.storageUsedBytes, let t = point.storageTotalBytes else { return nil }
                return (u, t)
            }
            guard let first = valid.first, let last = valid.last else { return ("—", String(localized: "unavailable")) }
            let delta = Int64(last.used) - Int64(first.used)
            let free = last.total > last.used ? last.total - last.used : 0
            return (
                Fmt.storage(last.used),
                String(localized: "\(Fmt.storage(free)) free · \(Fmt.signedStorageDelta(delta))")
            )
        }
    }

    private func detailCards(for metric: HistoryMetric, rawPoints: [HistoryPoint]) -> [StatCard] {
        guard let latest = rawPoints.last else { return [] }
        switch metric {
        case .cpu:
            let avg = rawPoints.reduce(0.0) { $0 + Double($1.cpu) } / Double(rawPoints.count)
            let peakPoint = rawPoints.max { $0.cpuPeak < $1.cpuPeak }
            let temps = rawPoints.compactMap(\.cpuTempValue)
            return [
                StatCard(id: "cur", title: String(localized: "Current"), symbol: "cpu",
                         value: Fmt.percent(Double(latest.cpu), scale: cpuScale),
                         subtitle: String(localized: "user \(Fmt.percent(Double(latest.cpuUser), scale: cpuScale)) · sys \(Fmt.percent(Double(latest.cpuSystem), scale: cpuScale))")),
                StatCard(id: "avg", title: String(localized: "Average"), symbol: "chart.line.flattrend.xyaxis",
                         value: Fmt.percent(avg, scale: cpuScale),
                         subtitle: state.range.label),
                StatCard(id: "max", title: String(localized: "Peak"), symbol: "arrow.up.right",
                         value: Fmt.percent(Double(peakPoint?.cpuPeak ?? 0), scale: cpuScale),
                         subtitle: peakPoint.map { Fmt.historyTooltipTime($0.timestamp, range: state.range) }),
                StatCard(id: "temp", title: String(localized: "Temperature"), symbol: "thermometer.medium",
                         value: Fmt.temperature(latest.cpuTempValue),
                         subtitle: temps.max().map { String(localized: "max \(Fmt.temperature($0))") })
            ]

        case .memory:
            let avgBytes = UInt64(rawPoints.reduce(0.0) { $0 + Double($1.memoryUsedBytes) } / Double(rawPoints.count))
            let peakPoint = rawPoints.max { $0.memoryUsedGB < $1.memoryUsedGB }
            let maxSwap = rawPoints.map(\.swapUsedBytes).max() ?? 0
            return [
                StatCard(id: "cur", title: String(localized: "Current"), symbol: "memorychip",
                         value: Fmt.bytes(latest.memoryUsedBytes),
                         subtitle: String(localized: "of \(Fmt.wholeGigabytes(latest.memoryTotalBytes)) · \(Fmt.percent(Double(latest.memoryFraction)))")),
                StatCard(id: "avg", title: String(localized: "Average"), symbol: "chart.line.flattrend.xyaxis",
                         value: Fmt.bytes(avgBytes),
                         subtitle: state.range.label),
                StatCard(id: "max", title: String(localized: "Peak"), symbol: "arrow.up.right",
                         value: Fmt.bytes(peakPoint?.memoryUsedBytes ?? 0),
                         subtitle: peakPoint.map { Fmt.historyTooltipTime($0.timestamp, range: state.range) }),
                StatCard(id: "swap", title: "Swap", symbol: "arrow.left.arrow.right",
                         value: Fmt.bytes(latest.swapUsedBytes),
                         subtitle: String(localized: "max \(Fmt.bytes(maxSwap))"))
            ]

        case .gpu:
            let valid = rawPoints.compactMap { point -> (value: Double, peak: Double, timestamp: TimeInterval)? in
                guard let v = point.gpuValue else { return nil }
                return (v, point.gpuPeakValue ?? v, point.timestamp)
            }
            let avg = valid.isEmpty ? 0 : valid.reduce(0.0) { $0 + $1.value } / Double(valid.count)
            let peak = valid.max { $0.peak < $1.peak }
            let temps = rawPoints.compactMap(\.gpuTempValue)
            return [
                StatCard(id: "cur", title: String(localized: "Current"), symbol: "display",
                         value: latest.gpuValue.map { Fmt.percent($0, scale: gpuScale) } ?? "—",
                         subtitle: monitor.chip.gpuCores.map { String(localized: "\($0) GPU cores") }),
                StatCard(id: "avg", title: String(localized: "Average"), symbol: "chart.line.flattrend.xyaxis",
                         value: valid.isEmpty ? "—" : Fmt.percent(avg, scale: gpuScale),
                         subtitle: state.range.label),
                StatCard(id: "max", title: String(localized: "Peak"), symbol: "arrow.up.right",
                         value: peak.map { Fmt.percent($0.peak, scale: gpuScale) } ?? "—",
                         subtitle: peak.map { Fmt.historyTooltipTime($0.timestamp, range: state.range) }),
                StatCard(id: "temp", title: String(localized: "Temperature"), symbol: "thermometer.medium",
                         value: Fmt.temperature(latest.gpuTempValue),
                         subtitle: temps.max().map { String(localized: "max \(Fmt.temperature($0))") })
            ]

        case .fans:
            let valid = rawPoints.compactMap { point -> (rpm: Double, fraction: Double?, timestamp: TimeInterval)? in
                guard let rpm = point.fanRPMValue else { return nil }
                return (rpm, point.fanFractionValue, point.timestamp)
            }
            let avg = valid.isEmpty ? 0 : valid.reduce(0.0) { $0 + $1.rpm } / Double(valid.count)
            let peak = valid.max { $0.rpm < $1.rpm }
            let currentRPM = latest.fanRPMValue
            let currentText = currentRPM.map { $0 < 1 ? String(localized: "Stopped") : String(localized: "\(Fmt.rpm($0)) rpm") } ?? "—"
            let avgText = valid.isEmpty ? "—" : (avg < 1 ? String(localized: "Stopped") : String(localized: "\(Fmt.rpm(avg)) rpm"))
            let peakText = peak.map { $0.rpm < 1 ? String(localized: "Stopped") : String(localized: "\(Fmt.rpm($0.rpm)) rpm") } ?? "—"
            let maxShare = valid.compactMap(\.fraction).max()
            return [
                StatCard(id: "cur", title: String(localized: "Current"), symbol: "fan",
                         value: currentText,
                         subtitle: latest.fanFractionValue.map { String(localized: "\(Fmt.percent($0)) of max") }),
                StatCard(id: "avg", title: String(localized: "Average"), symbol: "chart.line.flattrend.xyaxis",
                         value: avgText,
                         subtitle: state.range.label),
                StatCard(id: "max", title: String(localized: "Peak"), symbol: "arrow.up.right",
                         value: peakText,
                         subtitle: peak.map { Fmt.historyTooltipTime($0.timestamp, range: state.range) }),
                StatCard(id: "pct", title: String(localized: "Max Speed"), symbol: "gauge.with.needle",
                         value: maxShare.map { Fmt.percent($0) } ?? "—",
                         subtitle: String(localized: "\(monitor.fanCount) fans"))
            ]

        case .storage:
            let valid = rawPoints.compactMap { point -> (used: UInt64, total: UInt64, timestamp: TimeInterval)? in
                guard let u = point.storageUsedBytes, let t = point.storageTotalBytes else { return nil }
                return (u, t, point.timestamp)
            }
            let last = valid.last
            let first = valid.first
            let free = last.map { $0.total > $0.used ? $0.total - $0.used : 0 }
            let delta = (last != nil && first != nil) ? Int64(last!.used) - Int64(first!.used) : nil
            let minUsed = valid.map(\.used).min()
            let maxUsed = valid.map(\.used).max()
            return [
                StatCard(id: "cur", title: String(localized: "Used"), symbol: "internaldrive",
                         value: last.map { Fmt.storage($0.used) } ?? "—",
                         subtitle: last.map { String(localized: "of \(Fmt.storage($0.total))") }),
                StatCard(id: "free", title: String(localized: "Free"), symbol: "checkmark.circle",
                         value: free.map { Fmt.storage($0) } ?? "—",
                         subtitle: last.map { $0.total > 0 ? Fmt.percent(Double($0.used) / Double($0.total)) : "" }),
                StatCard(id: "delta", title: String(localized: "Change"), symbol: "arrow.up.arrow.down",
                         value: delta.map(Fmt.signedStorageDelta) ?? "—",
                         subtitle: state.range.label),
                StatCard(id: "minmax", title: String(localized: "Min / Max"), symbol: "ruler",
                         value: maxUsed.map { Fmt.storage($0) } ?? "—",
                         subtitle: minUsed.map { String(localized: "min \(Fmt.storage($0))") })
            ]
        }
    }
}

// MARK: - GPU-Optimized Interactive Canvas Chart

private struct ChartSample: Equatable, Sendable {
    let timestamp: TimeInterval
    let value: Double
    let peak: Double?
    let detail: String
}

private struct ChartSeries: Equatable, Sendable {
    let title: String
    let symbol: String
    let color: Color
    let samples: [ChartSample]
    let yDomain: ClosedRange<Double>
    let yAxisLabel: @Sendable (Double) -> String
    let hasPeaks: Bool

    static func == (lhs: ChartSeries, rhs: ChartSeries) -> Bool {
        lhs.title == rhs.title
            && lhs.color == rhs.color
            && lhs.yDomain == rhs.yDomain
            && lhs.hasPeaks == rhs.hasPeaks
            && lhs.samples == rhs.samples
    }
}

/// Interactive chart with strictly separated static Canvas layer and lightweight hover overlay so
/// moving the cursor at 120 Hz never re-tessellates the chart paths.
private struct HistoryChartView: View {
    let series: ChartSeries
    let timeDomain: ClosedRange<TimeInterval>
    let range: HistoryRange
    let height: CGFloat
    let compact: Bool

    @State private var hoverX: CGFloat?

    private var leftInset: CGFloat { compact ? 54 : 66 }
    private var bottomInset: CGFloat { 18 }
    private var topInset: CGFloat { 6 }
    private var rightInset: CGFloat { 6 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ChartPlotCanvas(
                series: series,
                timeDomain: timeDomain,
                range: range,
                leftInset: leftInset,
                rightInset: rightInset,
                topInset: topInset,
                bottomInset: bottomInset,
                compact: compact
            )
            .equatable()

            ChartHoverOverlay(
                series: series,
                timeDomain: timeDomain,
                range: range,
                hoverX: hoverX,
                leftInset: leftInset,
                rightInset: rightInset,
                topInset: topInset,
                bottomInset: bottomInset
            )
        }
        .frame(height: height)
        .contentShape(.rect)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hoverX = location.x
            case .ended:
                hoverX = nil
            }
        }
    }
}

private struct ChartPlotCanvas: View, Equatable {
    let series: ChartSeries
    let timeDomain: ClosedRange<TimeInterval>
    let range: HistoryRange
    let leftInset: CGFloat
    let rightInset: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let compact: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.series == rhs.series
            && lhs.timeDomain == rhs.timeDomain
            && lhs.range == rhs.range
            && lhs.compact == rhs.compact
    }

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(
                x: leftInset,
                y: topInset,
                width: max(1, size.width - leftInset - rightInset),
                height: max(1, size.height - topInset - bottomInset)
            )
            let ySpan = max(series.yDomain.upperBound - series.yDomain.lowerBound, 1e-9)
            let tSpan = max(timeDomain.upperBound - timeDomain.lowerBound, 1)

            // Horizontal gridlines & Y-axis labels.
            let ySteps = compact ? 2 : 4
            let gridColor = Color.primary.opacity(0.08)
            for step in 0...ySteps {
                let frac = Double(step) / Double(ySteps)
                let y = plot.maxY - CGFloat(frac) * plot.height
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(line, with: .color(gridColor), lineWidth: 1)

                let val = series.yDomain.lowerBound + frac * ySpan
                let label = Text(series.yAxisLabel(val))
                    .font(.system(size: 9.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                context.draw(label, at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
            }

            // X-axis time labels.
            let xSteps = compact ? 2 : 4
            for step in 0...xSteps {
                let frac = Double(step) / Double(xSteps)
                let x = plot.minX + CGFloat(frac) * plot.width
                let ts = timeDomain.lowerBound + frac * tSpan
                let label = Text(Fmt.historyAxisTime(ts, range: range))
                    .font(.system(size: 9.5, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                let anchor: UnitPoint = step == 0 ? .topLeading : (step == xSteps ? .topTrailing : .top)
                context.draw(label, at: CGPoint(x: x, y: plot.maxY + 4), anchor: anchor)
            }

            guard !series.samples.isEmpty else { return }

            func xPos(_ ts: TimeInterval) -> CGFloat {
                let frac = (ts - timeDomain.lowerBound) / tSpan
                return plot.minX + CGFloat(min(max(frac, 0), 1)) * plot.width
            }
            func yPos(_ value: Double) -> CGFloat {
                let frac = (value - series.yDomain.lowerBound) / ySpan
                return plot.maxY - CGFloat(min(max(frac, 0), 1)) * plot.height
            }

            // Split into contiguous segments around sleep/pause gaps.
            let gap = range.gapThreshold
            var segments: [ArraySlice<ChartSample>] = []
            var segStart = series.samples.startIndex
            for idx in series.samples.indices.dropFirst() {
                if series.samples[idx].timestamp - series.samples[idx - 1].timestamp > gap {
                    segments.append(series.samples[segStart..<idx])
                    segStart = idx
                }
            }
            segments.append(series.samples[segStart..<series.samples.endIndex])

            let areaGradient = Gradient(colors: [series.color.opacity(0.32), series.color.opacity(0.03)])
            let peakGradient = Gradient(colors: [series.color.opacity(0.18), series.color.opacity(0.02)])

            context.clip(to: Path(plot.insetBy(dx: 0, dy: -2)))

            for segment in segments {
                guard let first = segment.first, let last = segment.last else { continue }
                if segment.count == 1 {
                    let pt = CGPoint(x: xPos(first.timestamp), y: yPos(first.value))
                    context.fill(Path(ellipseIn: CGRect(x: pt.x - 2.5, y: pt.y - 2.5, width: 5, height: 5)),
                                 with: .color(series.color))
                    continue
                }

                // Optional peak envelope (coarse ranges: 6h, 24h, 7d).
                if series.hasPeaks {
                    var peakArea = Path()
                    var peakLine = Path()
                    let x0 = xPos(first.timestamp)
                    peakArea.move(to: CGPoint(x: x0, y: plot.maxY))
                    for (offset, sample) in segment.enumerated() {
                        let p = CGPoint(x: xPos(sample.timestamp), y: yPos(sample.peak ?? sample.value))
                        peakArea.addLine(to: p)
                        if offset == 0 { peakLine.move(to: p) } else { peakLine.addLine(to: p) }
                    }
                    peakArea.addLine(to: CGPoint(x: xPos(last.timestamp), y: plot.maxY))
                    peakArea.closeSubpath()
                    context.fill(peakArea, with: .linearGradient(peakGradient, startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
                    context.stroke(peakLine, with: .color(series.color.opacity(0.38)),
                                   style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                }

                // Main area + line.
                var area = Path()
                var stroke = Path()
                area.move(to: CGPoint(x: xPos(first.timestamp), y: plot.maxY))
                for (offset, sample) in segment.enumerated() {
                    let p = CGPoint(x: xPos(sample.timestamp), y: yPos(sample.value))
                    area.addLine(to: p)
                    if offset == 0 { stroke.move(to: p) } else { stroke.addLine(to: p) }
                }
                area.addLine(to: CGPoint(x: xPos(last.timestamp), y: plot.maxY))
                area.closeSubpath()

                context.fill(area, with: .linearGradient(areaGradient, startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
                context.stroke(stroke, with: .color(series.color),
                               style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct ChartHoverOverlay: View {
    let series: ChartSeries
    let timeDomain: ClosedRange<TimeInterval>
    let range: HistoryRange
    let hoverX: CGFloat?
    let leftInset: CGFloat
    let rightInset: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat

    var body: some View {
        GeometryReader { proxy in
            if let hoverX, !series.samples.isEmpty {
                let plot = CGRect(
                    x: leftInset,
                    y: topInset,
                    width: max(1, proxy.size.width - leftInset - rightInset),
                    height: max(1, proxy.size.height - topInset - bottomInset)
                )
                if hoverX >= plot.minX && hoverX <= plot.maxX {
                    let tSpan = max(timeDomain.upperBound - timeDomain.lowerBound, 1)
                    let targetTS = timeDomain.lowerBound + Double((hoverX - plot.minX) / plot.width) * tSpan
                    if let sample = nearestSample(to: targetTS) {
                        let sx = plot.minX + CGFloat(min(max((sample.timestamp - timeDomain.lowerBound) / tSpan, 0), 1)) * plot.width
                        let ySpan = max(series.yDomain.upperBound - series.yDomain.lowerBound, 1e-9)
                        let sy = plot.maxY - CGFloat(min(max((sample.value - series.yDomain.lowerBound) / ySpan, 0), 1)) * plot.height
                        let showLeft = sx > plot.midX

                        ZStack(alignment: .topLeading) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.25))
                                .frame(width: 1, height: plot.height)
                                .position(x: sx, y: plot.midY)

                            Circle()
                                .fill(series.color)
                                .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                                .frame(width: 8, height: 8)
                                .position(x: sx, y: sy)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(Fmt.historyTooltipTime(sample.timestamp, range: range))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                Text(sample.detail)
                                    .font(.system(size: 11, weight: .medium))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: .rect(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                            .fixedSize()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showLeft ? .topLeading : .topTrailing)
                            .padding(.top, plot.minY + 2)
                            .padding(.leading, showLeft ? plot.minX + 6 : 0)
                            .padding(.trailing, showLeft ? 0 : rightInset + 6)
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    /// Binary search O(log N) for the closest sample to `timestamp`.
    private func nearestSample(to timestamp: TimeInterval) -> ChartSample? {
        let samples = series.samples
        guard !samples.isEmpty else { return nil }
        var lo = 0, hi = samples.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].timestamp < timestamp { lo = mid + 1 } else { hi = mid }
        }
        let candidate = samples[lo]
        if lo > 0 {
            let prev = samples[lo - 1]
            if abs(prev.timestamp - timestamp) < abs(candidate.timestamp - timestamp) {
                return prev
            }
        }
        return candidate
    }
}
