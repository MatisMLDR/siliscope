import SwiftUI

/// Throttling tile, in place of the Fans tile on a Mac without fans (MacBook Air). The verdict comes from
/// the thermal pressure macOS reports, or from a slowdown measured on the clocks under load, confirmed
/// over two readings while hot (Docs/Throttling.md).
struct ThrottlingTile: View {
    let throttling: ThrottlingSnapshot
    let hasSample: Bool
    /// Fastest core group, "CPU performance" up to M4 ("CPU super" from M5 on): named in the help.
    var coreTitle = "CPU"

    private var level: ThrottlingLevel? { hasSample ? throttling.level : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("Throttling", systemImage: "thermometer.variable")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(level?.label ?? "—")
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .foregroundStyle(level.map(Self.color) ?? .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.interpolate)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if hasSample, let footnote {
                Label(footnote.text, systemImage: footnote.symbol)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 3)
                    .help(footnote.help)
            }
            if hasSample, let durations {
                Text(durations)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .metricTile(tint: level.map(Self.color) ?? .secondary) {
            LevelGauge(level: level)
        }
        .animation(.easeInOut, value: level)
        .accessibilityElement(children: .combine)
        .help(help)
    }

    private var caption: String {
        guard hasSample else { return String(localized: "measuring") }
        switch level {
        case nil: return String(localized: "unavailable")
        case .nominal: return String(localized: "no slowdown detected")
        case .possible: return String(localized: "moderate pressure")
        case .active:
            if let pressure = throttling.pressure, pressure >= .heavy { return String(localized: "performance reduced") }
            switch (throttling.cpu.slowed, throttling.gpu.slowed) {
            case (true, true): return String(localized: "CPU and GPU slowed down")
            case (false, true): return String(localized: "GPU slowed down")
            default: return String(localized: "CPU slowed down")
            }
        case .severe: return String(localized: "thermal protection")
        case .critical: return String(localized: "thermal sleep imminent")
        }
    }

    /// Low Power Mode first: it lowers the clocks too, without any heat. Otherwise the clock of the fastest
    /// cores (or of the GPU when only it is slowed), with how far it is below full load once heat is involved.
    private var footnote: MetricTile.Footnote? {
        if throttling.lowPowerModeEnabled {
            return .init(text: String(localized: "Low Power Mode"), symbol: "leaf",
                         help: String(localized: "Low Power Mode lowers the clocks on its own, whatever the temperature."))
        }
        let isGPU = throttling.shownDomainIsGPU
        let domain = isGPU ? throttling.gpu : throttling.cpu
        let symbol = isGPU ? "display" : "cpu"
        guard let activity = domain.activity else { return nil }
        let help = String(localized: "\(isGPU ? "GPU" : coreTitle): average clock over the last reading.")
        guard let clock = domain.clockMHz else {
            return activity == 0 ? .init(text: String(localized: "Cores idle"), symbol: symbol, help: help) : nil
        }
        guard let reduction = throttling.shownReduction(domain) else {
            return .init(text: Fmt.frequency(clock), symbol: symbol, help: help)
        }
        let percent = Fmt.percent(reduction)
        return .init(text: String(localized: "\(Fmt.frequency(clock)) · −\(percent)"), symbol: symbol,
                     help: help + "\n" + String(localized: "\(percent) below its full-load clock."))
    }

    /// "This episode 4 min · Session 12 min", only once heat has slowed the Mac down.
    private var durations: String? {
        var parts: [String] = []
        if let episode = throttling.episode {
            parts.append(String(localized: "This episode \(Fmt.observedDuration(episode))"))
        }
        if throttling.sessionTotal >= 1 {
            parts.append(String(localized: "Session \(Fmt.observedDuration(throttling.sessionTotal))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var help: String {
        var lines = [String(localized: "None: no slowdown detected. Possible: moderate thermal pressure, macOS may start to slow the Mac down. Active: macOS lowers clocks and power, or the clocks measured under full load fell at least 10% below full speed while hot. Severe: thermal protection. Critical: thermal sleep imminent.")]
        if let pressure = throttling.pressure {
            lines.append(String(localized: "Thermal pressure reported by macOS: \(pressure.name)."))
        } else if hasSample {
            lines.append(String(localized: "macOS's thermal pressure cannot be read: only the measured clocks count."))
        }
        for (title, domain) in [(coreTitle, throttling.cpu), ("GPU", throttling.gpu)] where domain.slowed {
            if let reduction = domain.reduction, let clock = domain.clockMHz, let fullLoad = domain.fullLoadMHz {
                lines.append(String(localized: "\(title): \(Fmt.percent(reduction)) below its full-load clock (\(Fmt.frequency(clock)) of \(Fmt.frequency(fullLoad))), at \(Fmt.temperature(domain.temperature))."))
            }
        }
        if let limit = throttling.gpuThermalLimit, limit > 0 {
            lines.append(String(localized: "The GPU's power controller held its clock down for heat \(Fmt.percent(limit)) of the time."))
        }
        for (title, domain) in [(coreTitle, throttling.cpu), ("GPU", throttling.gpu)] {
            if let fullLoad = domain.fullLoadMHz {
                lines.append(String(localized: "Full-load clock of \(title) on this Mac: \(Fmt.frequency(fullLoad))."))
            }
        }
        if throttling.cpu.fullLoadMHz == nil || throttling.gpu.fullLoadMHz == nil {
            lines.append(String(localized: "Full-load clocks are learned the first time the cores and the GPU run flat out, before any heat."))
        }
        if throttling.sessionTotal >= 1 {
            lines.append(String(localized: "Throttled \(Fmt.observedDuration(throttling.sessionTotal)) since launch, counting only the time Siliscope was reading."))
        }
        return lines.joined(separator: "\n")
    }

    static func color(_ level: ThrottlingLevel) -> Color {
        switch level {
        case .nominal: LoadLevel.calm.color
        case .possible: .yellow
        case .active: .orange
        case .severe, .critical: .red
        }
    }
}

/// Four steps, Possible to Critical, in place of a history curve.
private struct LevelGauge: View {
    let level: ThrottlingLevel?
    private static let steps: [ThrottlingLevel] = [.possible, .active, .severe, .critical]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.steps, id: \.self) { step in
                Capsule()
                    .fill(isReached(step) ? AnyShapeStyle(ThrottlingTile.color(step)) : AnyShapeStyle(.quaternary))
                    .frame(height: 6)
            }
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 12)
        .accessibilityHidden(true)
    }

    private func isReached(_ step: ThrottlingLevel) -> Bool {
        guard let level else { return false }
        return level >= step
    }
}
