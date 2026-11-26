import SwiftUI

/// Fan tile, laid out like CPU/GPU: average speed, history curve, then in small type the temperature
/// of the air they move. Shown only on Macs with fans.
struct FanTile: View {
    let monitor: SystemMonitor

    var body: some View {
        let fans = monitor.fans
        let fraction = FanReading.averageFraction(fans)
        let level = LoadLevel(fraction: fraction ?? 0)
        let speed = value(fans)
        return VStack(alignment: .leading, spacing: 2) {
            Label("Fans", systemImage: "fan")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(speed)
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(.default, value: speed)
            Text(caption(fans, fraction))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            airTemperatures
                .padding(.top, 3)
            Spacer(minLength: 0)
        }
        .metricTile(tint: level.color) {
            Sparkline(values: monitor.fanHistory, capacity: SystemMonitor.historyLength, color: level.color)
                .frame(height: 40)
        }
        .animation(.easeInOut, value: level)
        .help(help(fans))
    }

    /// Low-key: left/right airflow on one line, air near the lid below.
    @ViewBuilder
    private var airTemperatures: some View {
        let temperatures = monitor.temperatures
        let left = temperatures.airflowLeft, right = temperatures.airflowRight
        VStack(alignment: .leading, spacing: 1) {
            if left != nil || right != nil {
                HStack(spacing: 4) {
                    Text("Airflow")
                    Spacer(minLength: 2)
                    Text("L \(degrees(left))")
                    Text("R \(degrees(right))")
                }
            }
            if let ambient = temperatures.ambient {
                HStack(spacing: 4) {
                    Text("Air near the lid")
                    Spacer(minLength: 2)
                    Text(degrees(ambient))
                }
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.tertiary)
        .monospacedDigit()
        .lineLimit(1)
    }

    private func degrees(_ celsius: Double?) -> String {
        guard monitor.hasSample, let celsius, celsius.isFinite else { return "—" }
        return "\(Int(celsius.rounded()))°"
    }

    private func value(_ fans: [FanReading]) -> String {
        guard monitor.hasSample, !fans.isEmpty else { return "—" }
        if fans.allSatisfy(\.isStopped) { return String(localized: "Stopped") }
        let average = fans.reduce(0) { $0 + $1.rpm } / Double(fans.count)
        return String(localized: "\(Fmt.rpm(average)) rpm")
    }

    /// "31% · 2,317 · 2,502": share of the maximum, then each fan in order 1, 2.
    private func caption(_ fans: [FanReading], _ fraction: Double?) -> String {
        guard monitor.hasSample else { return String(localized: "measuring") }
        if fans.isEmpty { return String(localized: "unavailable") }
        if fans.allSatisfy(\.isStopped) { return String(localized: "idle") }
        var parts = fraction.map { [String(localized: "\(Fmt.percent($0)) of max")] } ?? []
        if fans.count > 1 {
            parts.append(fans.map { $0.isStopped ? String(localized: "stopped") : Fmt.rpm($0.rpm) }.joined(separator: " · "))
        }
        return parts.isEmpty ? String(localized: "average") : parts.joined(separator: " · ")
    }

    private func help(_ fans: [FanReading]) -> String {
        var lines = fans.map { fan in
            fan.isStopped ? String(localized: "\(fan.name): stopped") : String(localized: "\(fan.name): \(Fmt.rpm(fan.rpm)) rpm")
        }
        // Sensors found on recent laptops: a Mac mini, Mac Studio or Air may not have them.
        let temperatures = monitor.temperatures
        if temperatures.airflowLeft != nil || temperatures.airflowRight != nil {
            lines.append(String(localized: "Airflow: air at the left (TaLP) and right (TaRF) vents."))
        }
        if temperatures.ambient != nil {
            lines.append(String(localized: "Air near the lid (TAOL): ambient air, not the surface of the case."))
        }
        return lines.joined(separator: "\n")
    }
}
