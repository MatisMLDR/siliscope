import SwiftUI

/// Running simulators, each with a button that shuts it down through simctl. The panel shows the block only
/// while at least one runs: a forgotten simulator holds 2 to 3 GB of RAM for days.
struct SimulatorListView: View {
    /// Beyond it, the last row points to the Processes window, which lists them all.
    static let maximumRows = 3

    let simulators: [SimulatorUsage]
    let monitor: SystemMonitor
    var openProcesses: (@MainActor () -> Void)?

    /// Rows the block takes in the panel: the apps list gives up as many.
    static func rowCount(for count: Int) -> Int { min(count, maximumRows) }

    var body: some View {
        // Stable order: the reading sorts by memory, which would swap rows under the pointer.
        let sorted = simulators.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let shown = sorted.count > Self.maximumRows ? Array(sorted.prefix(Self.maximumRows - 1)) : sorted

        VStack(spacing: 0) {
            ForEach(shown) { simulator in
                SimulatorRow(
                    simulator: simulator,
                    shuttingDown: monitor.simulatorsShuttingDown.contains(simulator.id),
                    error: monitor.simulatorErrors[simulator.id],
                    shutDown: { monitor.shutDown([simulator]) }
                )
            }
            if shown.count < sorted.count {
                moreRow(sorted.count - shown.count)
            }
        }
        .animation(.snappy, value: shown.map(\.id))
        // Compact: the block costs the panel less than the app rows it replaces, even with three core
        // groups (PanelLayoutChecks).
        .glassBlock(verticalPadding: 4)
    }

    private func moreRow(_ count: Int) -> some View {
        Button {
            openProcesses?()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                Text("\(count) more simulators…")
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(height: SimulatorRow.controlSide)
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(openProcesses == nil)
        .help("Every running simulator is listed in the Processes window")
    }
}

private struct SimulatorRow: View {
    /// Side of the Shut Down button, and of the spinner that replaces it.
    static let controlSide: CGFloat = 22

    let simulator: SimulatorUsage
    let shuttingDown: Bool
    let error: String?
    let shutDown: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: simulator.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
            Text(simulator.name)
                .lineLimit(1)
                .truncationMode(.middle)
            detail
            Spacer(minLength: 8)
            Text(Fmt.bytes(simulator.memory))
                .fontWeight(.medium)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            control
        }
        .font(.callout)
        .padding(.vertical, 3)
        .padding(.leading, 6)
        .opacity(shuttingDown ? 0.6 : 1)
        .animation(.easeInOut, value: shuttingDown)
        .help(simulator.runtime.map { "\(simulator.name) · \($0)" } ?? simulator.name)
    }

    @ViewBuilder
    private var detail: some View {
        if let error {
            Text("Shutdown failed")
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
                .lineLimit(1)
                .fixedSize()
                .help(error)
        } else if let runtime = simulator.runtime {
            Text(runtime)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder
    private var control: some View {
        if shuttingDown {
            ProgressView()
                .controlSize(.small)
                .frame(width: Self.controlSide, height: Self.controlSide)
                .help(String(localized: "Shutting down \(simulator.name)…"))
        } else {
            Button(action: shutDown) {
                Image(systemName: "power")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .frame(width: Self.controlSide, height: Self.controlSide)
            .help(String(localized: "Shut down \(simulator.name)"))
            .accessibilityLabel(String(localized: "Shut down \(simulator.name)"))
        }
    }
}
