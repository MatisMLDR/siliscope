import SwiftUI

struct MetricTile: View {
    struct Footnote {
        let text: String
        let symbol: String
        let help: String
    }

    enum Gauge {
        case history([Double])
        case fill(Double)
    }

    let title: String
    let symbol: String
    let value: String
    let caption: String
    let gauge: Gauge
    let level: LoadLevel
    var footnote: Footnote? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            // Not animated: the value changes at every reading, and animating it every 2 s costs more
            // than everything else in the open panel (Docs/Performance.md).
            Text(value)
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let footnote {
                Label(footnote.text, systemImage: footnote.symbol)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 3)
                    .help(footnote.help)
            }
            Spacer(minLength: 0)
        }
        .metricTile(tint: level.color) {
            switch gauge {
            case .history(let values):
                Sparkline(values: values, capacity: SystemMonitor.historyLength, color: level.color)
                    .frame(height: 40)
            case .fill(let fraction):
                CapacityBar(fraction: fraction, color: level.color)
            }
        }
        .animation(.easeInOut, value: level)
    }
}

/// How full a capacity is (storage), in place of the history curve.
private struct CapacityBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.65), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, proxy.size.width * min(max(fraction, 0), 1)))
                }
        }
        .frame(height: 6)
        .padding(.horizontal, 11)
        .padding(.bottom, 12)
        .animation(.easeInOut, value: fraction)
    }
}
