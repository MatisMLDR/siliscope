import SwiftUI

/// Load of each core group and of the GPU, then memory pressure: one line each.
struct MacLoadView: View {
    let monitor: SystemMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Mac Load", systemImage: "gauge.with.dots.needle.50percent")
                .font(.callout.weight(.semibold))
                .help("Share of time the cores are busy, and their average frequency against the declared maximum. Near max means almost all the capacity is in use, at a frequency close to the maximum.")
            // One row per hw.perflevel tier: two up to M5, three on M6 (super, performance, efficiency).
            let chip = monitor.chip, frequencies = monitor.frequencies
            if chip.clusters.isEmpty {
                domainRow("CPU", frequencies.cluster(0))
            } else {
                ForEach(chip.clusters.indices, id: \.self) { index in
                    domainRow(chip.clusters[index].title, frequencies.cluster(index))
                }
            }
            domainRow("GPU", frequencies.gpu)
            Divider()
            pressureRow
        }
        .font(.callout)
        .glassBlock()
    }

    private func domainRow(_ title: String, _ domain: ClockDomainSnapshot) -> some View {
        let load = DomainLoad(domain: domain)
        return row(color: load.color, title: title) {
            Text(domain.activity.map { Fmt.percent($0) } ?? "—")
                .fontWeight(.medium)
                .frame(width: 44, alignment: .trailing)
            Text(frequencyLabel(domain))
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.85)
                .frame(width: 104, alignment: .trailing)
        }
        .help(String(localized: "\(title): \(load.label.lowercased())"))
        .accessibilityElement(children: .combine)
        .accessibilityValue(load.label)
    }

    private var pressureRow: some View {
        let memory = monitor.memory
        let hasSample = monitor.hasSample
        return row(color: hasSample ? LoadLevel(pressure: memory.pressure).color : .secondary,
                   title: String(localized: "Memory pressure")) {
            Text(hasSample ? pressureLabel(memory.pressure) : "—")
                .fontWeight(.medium)
        }
        .help(hasSample
              ? String(localized: "Level reported by macOS, as in Activity Monitor. Swap used: \(Fmt.bytes(memory.swapUsed)).")
              : String(localized: "Measuring…"))
        .accessibilityElement(children: .combine)
    }

    private func row<Trailing: View>(color: Color, title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 4)
            trailing()
        }
        .lineLimit(1)
        .monospacedDigit()
        .animation(.easeInOut, value: color)
    }

    private func pressureLabel(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: String(localized: "Normal", comment: "Memory pressure")
        case .warning: String(localized: "High", comment: "Memory pressure")
        case .critical: String(localized: "Critical", comment: "Memory pressure")
        }
    }

    private func frequencyLabel(_ domain: ClockDomainSnapshot) -> String {
        guard domain.frequencyMHz != nil else {
            return domain.activity == 0 ? String(localized: "Idle") : String(localized: "Unavailable")
        }
        if let maximum = domain.maximumMHz {
            return Fmt.frequency(domain.frequencyMHz, of: maximum)
        }
        return Fmt.frequency(domain.frequencyMHz)
    }

    private enum DomainLoad {
        case unknown, idle, light, moderate, heavy, nearMaximum

        init(domain: ClockDomainSnapshot) {
            guard let activity = domain.activity else { self = .unknown; return }
            switch activity {
            case ..<0.01: self = .idle
            case ..<0.4: self = .light
            case ..<0.9: self = .moderate
            default:
                self = (domain.fractionOfMaximum ?? 0) >= 0.9 ? .nearMaximum : .heavy
            }
        }

        var label: String {
            switch self {
            case .unknown: String(localized: "Unavailable")
            case .idle: String(localized: "Idle")
            case .light: String(localized: "Light load")
            case .moderate: String(localized: "Moderate load")
            case .heavy: String(localized: "Heavy load")
            case .nearMaximum: String(localized: "Near max")
            }
        }

        var color: Color {
            switch self {
            case .unknown, .idle: .secondary
            case .light: .blue
            case .moderate: .orange
            case .heavy, .nearMaximum: .red
            }
        }
    }
}
