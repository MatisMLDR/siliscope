import AppKit
import SwiftUI

/// Processes window: everything running, sorted by type, with the details of each process.
struct ProcessExplorerView: View {
    let monitor: SystemMonitor
    @State private var kind: ProcessKind?
    @State private var search = ""
    @State private var selection: ProcessGroup.ID?
    @State private var sortOrder = [KeyPathComparator(\ProcessGroup.cpu, order: .reverse)]

    /// `selection`: the row selected when the window opens.
    init(monitor: SystemMonitor, selection: ProcessGroup.ID? = nil) {
        self.monitor = monitor
        _selection = State(initialValue: selection)
    }

    private var rows: [ProcessGroup] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let rows = monitor.processGroups
            .filter { kind == nil || $0.kind == kind }
            .filter { group in
                query.isEmpty || group.name.localizedStandardContains(query) || group.path.localizedStandardContains(query)
                    || group.processes.contains { $0.name.localizedStandardContains(query) || String($0.id) == query }
            }
        return Self.sorted(rows, by: sortOrder.first ?? KeyPathComparator(\ProcessGroup.cpu, order: .reverse))
    }

    /// Direct sort: `sorted(using:)` goes through dynamic key paths, too slow for 600 rows every 2 s.
    /// Ties are broken by ID, or the hundreds of rows at 0% would change order on every reading.
    private static func sorted(_ rows: [ProcessGroup], by comparator: KeyPathComparator<ProcessGroup>) -> [ProcessGroup] {
        let now = Date.now
        func key(_ group: ProcessGroup) -> Double {
            switch comparator.keyPath {
            case \ProcessGroup.gpu: group.gpu
            case \ProcessGroup.memory: Double(group.memory)
            case \ProcessGroup.processCount: Double(group.processes.count)
            case \ProcessGroup.age: group.startedAt.map { now.timeIntervalSince($0) } ?? 0
            default: group.cpu
            }
        }
        let forward = comparator.order == .forward
        switch comparator.keyPath {
        case \ProcessGroup.name, \ProcessGroup.kindLabel:
            let byKind = comparator.keyPath == \ProcessGroup.kindLabel
            return rows.sorted { a, b in
                let order = byKind ? a.kind.label.compare(b.kind.label) : a.name.localizedStandardCompare(b.name)
                if order == .orderedSame { return a.id < b.id }
                return forward ? order == .orderedAscending : order == .orderedDescending
            }
        default:
            let keyed = rows.map { (key: key($0), group: $0) }
            return keyed.sorted { a, b in
                if a.key != b.key { return forward ? a.key < b.key : a.key > b.key }
                return a.group.id < b.group.id
            }.map(\.group)
        }
    }

    var body: some View {
        let rows = rows
        let selectedGroup = selection.flatMap { id in monitor.processGroups.first { $0.id == id } }
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            summary
            HStack(alignment: .top, spacing: 14) {
                table(rows)
                Group {
                    if let group = selectedGroup {
                        let processes = Dictionary(monitor.processGroups.flatMap(\.processes).map { ($0.id, $0) }) { first, _ in first }
                        ProcessGroupDetail(group: group, trend: monitor.processTrends[group.id] ?? ProcessTrend(),
                                           processes: processes, monitor: monitor)
                            .id(group.id)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "sidebar.right",
                                               description: Text("Select a row to see its processes, what launched them and their command line."))
                    }
                }
                .frame(width: 416)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
            }
            .frame(maxHeight: .infinity)
            Text(footerNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(minWidth: 1040, minHeight: 640)
    }

    private var footerNote: String {
        switch monitor.percentScale {
        case .total:
            return String(localized: "Refreshed every 2 s while this window is open. CPU and GPU out of \(Fmt.percent(1)) of the whole chip. Memory: real footprint, as in Activity Monitor.")
        case .perCore:
            var maxima = ["CPU \(Fmt.percent(1, scale: monitor.chip.cpuCores))"]
            if let gpuCores = monitor.chip.gpuCores { maxima.append("GPU \(Fmt.percent(1, scale: gpuCores))") }
            return String(localized: "Refreshed every 2 s while this window is open. CPU and GPU per core (100% = one core, max \(maxima.joined(separator: ", "))). Memory: real footprint, as in Activity Monitor.")
        }
    }

    private func formatCPU(_ raw: Double) -> String {
        Fmt.corePercent(monitor.percentScale.processCPU(raw, cores: monitor.chip.cpuCores))
    }

    private func formatGPU(_ raw: Double) -> String {
        Fmt.corePercent(monitor.percentScale.processGPU(raw, cores: monitor.chip.gpuCores))
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("Type", selection: $kind) {
                Text("All").tag(ProcessKind?.none)
                ForEach(ProcessKind.allCases) { Text($0.pluralLabel).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            TextField("Search a name, a path or a PID", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            Spacer(minLength: 0)
            if monitor.processGroups.isEmpty {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var summary: some View {
        let groups = monitor.processGroups
        return HStack(spacing: 10) {
            ForEach(ProcessKind.allCases) { kind in
                let members = groups.filter { $0.kind == kind }
                Button {
                    self.kind = self.kind == kind ? nil : kind
                } label: {
                    stat(kind: kind, groups: members)
                }
                .buttonStyle(.plain)
                .help(self.kind == kind ? String(localized: "Show all") : String(localized: "Show only: \(kind.pluralLabel)"))
            }
        }
    }

    private func stat(kind: ProcessKind, groups: [ProcessGroup]) -> some View {
        let processCount = groups.reduce(0) { $0 + $1.processes.count }
        let memory = groups.reduce(0) { $0 + $1.memory }
        let cpu = groups.reduce(0) { $0 + $1.cpu }
        let gpu = groups.reduce(0) { $0 + $1.gpu }
        return VStack(alignment: .leading, spacing: 3) {
            Label(kind.pluralLabel, systemImage: kind.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(Fmt.bytes(memory)).font(.title3.weight(.semibold)).monospacedDigit()
            Text("\(groups.count) · \(processCount) proc. · CPU \(formatCPU(cpu)) · GPU \(formatGPU(gpu))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(self.kind == kind ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }

    private func table(_ rows: [ProcessGroup]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { group in
                HStack(spacing: 7) {
                    ProcessIcon(group: group).frame(width: 16, height: 16)
                    Text(group.name).lineLimit(1).truncationMode(.middle)
                }
                .help(group.path)
            }
            .width(min: 140, ideal: 210)
            TableColumn("Type", value: \.kindLabel) { Text($0.kind.label).foregroundStyle(.secondary) }
                .width(min: 68, ideal: 86)
            TableColumn("CPU", value: \.cpu) { Text(formatCPU($0.cpu)).monospacedDigit() }
                .width(min: 62, ideal: 74)
            TableColumn("GPU", value: \.gpu) { Text(formatGPU($0.gpu)).monospacedDigit() }
                .width(min: 62, ideal: 74)
            TableColumn("Memory", value: \.memory) { Text(Fmt.bytes($0.memory)).monospacedDigit() }
                .width(min: 60, ideal: 75)
            TableColumn("Proc.", value: \.processCount) { Text("\($0.processCount)").monospacedDigit() }
                .width(min: 36, ideal: 44)
            TableColumn("Running For", value: \.age) { group in
                Text(group.startedAt.map { Fmt.uptime(Date.now.timeIntervalSince($0)) } ?? "—").monospacedDigit()
            }
            .width(min: 60, ideal: 78)
        }
        .overlay {
            if !monitor.processGroups.isEmpty, rows.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }
}

extension ProcessGroup {
    var kindLabel: String { kind.label }
    var processCount: Int { processes.count }
    var age: TimeInterval { startedAt.map { Date.now.timeIntervalSince($0) } ?? 0 }
}

private struct ProcessIcon: View {
    let group: ProcessGroup

    var body: some View {
        if let path = group.bundlePath {
            Image(nsImage: IconCache.icon(forBundle: path)).resizable()
        } else {
            Image(systemName: group.kind == .simulator ? "iphone" : "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Details of a row: figures, trend, processes, and for the selected process its command line,
/// what launched it and how to end it.
struct ProcessGroupDetail: View {
    let group: ProcessGroup
    let trend: ProcessTrend
    let processes: [pid_t: ProcessUsage]
    let monitor: SystemMonitor
    @State private var selectedPID: pid_t?
    @State private var cachedArguments: (pid: pid_t, values: [String])?
    @State private var pending: PendingAction?
    @State private var feedback: String?

    private enum PendingAction: Identifiable {
        case terminate(ProcessUsage, force: Bool)
        case quitApp
        case shutDownSimulator(SimulatorUsage)

        var id: String {
            switch self {
            case .terminate(let process, let force): "\(process.id)-\(force)"
            case .quitApp: "app"
            case .shutDownSimulator(let simulator): simulator.id
            }
        }
    }

    private var selectedProcess: ProcessUsage? {
        group.processes.first { $0.id == selectedPID } ?? (group.processes.count == 1 ? group.processes.first : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            stats
            trends
            Divider()
            HStack(spacing: 8) {
                Text("Processes (\(group.processes.count))").font(.callout.weight(.semibold))
                Spacer(minLength: 4)
                Text("CPU").font(.caption2).foregroundStyle(.tertiary).frame(width: 52, alignment: .trailing)
                Text("GPU").font(.caption2).foregroundStyle(.tertiary).frame(width: 52, alignment: .trailing)
                Text("Memory").font(.caption2).foregroundStyle(.tertiary).frame(width: 58, alignment: .trailing)
            }
            List(group.processes.prefix(300), selection: $selectedPID) { process in
                let scaledGPU = monitor.percentScale.processGPU(process.gpu, cores: monitor.chip.gpuCores)
                HStack(spacing: 8) {
                    Text(process.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(formatCPU(process.cpu))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 52, alignment: .trailing)
                    Text(scaledGPU >= 0.05 ? Fmt.corePercent(scaledGPU) : "—")
                        .monospacedDigit()
                        .foregroundStyle(scaledGPU >= 0.05 ? .secondary : .tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 52, alignment: .trailing)
                    Text(Fmt.bytes(process.memory)).monospacedDigit().frame(width: 58, alignment: .trailing)
                }
                .font(.caption)
                .tag(process.id)
            }
            .listStyle(.bordered)
            .frame(minHeight: 90, maxHeight: .infinity)
            if let process = selectedProcess {
                processDetail(process)
            } else {
                Text("Select a process to see its command line and what launched it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let simulator = group.simulator, let error = monitor.simulatorErrors[simulator.id] {
                Text("Shutdown failed: \(error)").font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else if let feedback {
                Text(feedback).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .task(id: selectedProcess?.id) {
            guard let process = selectedProcess, process.uid == getuid() else {
                cachedArguments = nil
                return
            }
            if cachedArguments?.pid != process.id {
                let pid = process.id
                let args = await Task.detached(priority: .userInitiated) { LibProc.arguments(of: pid) }.value
                cachedArguments = (pid, args)
            }
        }
        .confirmationDialog(confirmationTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { action in
            Button(confirmationButton(action), role: .destructive) { perform(action) }
        } message: { action in
            Text(confirmationMessage(action))
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            ProcessIcon(group: group).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(group.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(group.kind.label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                }
                Text(group.path.isEmpty ? String(localized: "Unreadable path") : group.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    if !group.path.isEmpty, FileManager.default.fileExists(atPath: group.path) {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: group.path)])
                        }
                    }
                    if group.kind == .app {
                        Button("Quit App", systemImage: "xmark.circle") { pending = .quitApp }
                    }
                    if let simulator = group.simulator {
                        Button("Shut Down", systemImage: "power") { pending = .shutDownSimulator(simulator) }
                            .disabled(monitor.simulatorsShuttingDown.contains(simulator.id))
                    }
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
    }

    private var stats: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                statLabel("CPU")
                statLabel("GPU")
                statLabel(String(localized: "Memory"))
                statLabel(String(localized: "Proc."))
                statLabel(String(localized: "Running For"))
            }
            GridRow {
                statValue(formatCPU(group.cpu))
                statValue(formatGPU(group.gpu))
                statValue(Fmt.bytes(group.memory))
                statValue("\(group.processes.count)")
                statValue(group.startedAt.map { Fmt.uptime(Date.now.timeIntervalSince($0)) } ?? "—")
                    .help(group.startedAt.map { String(localized: "Oldest process started \($0.formatted(date: .abbreviated, time: .shortened))") } ?? "")
            }
        }
    }

    private func formatCPU(_ raw: Double) -> String {
        Fmt.corePercent(monitor.percentScale.processCPU(raw, cores: monitor.chip.cpuCores))
    }

    private func formatGPU(_ raw: Double) -> String {
        Fmt.corePercent(monitor.percentScale.processGPU(raw, cores: monitor.chip.gpuCores))
    }

    private func statLabel(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
    }

    private func statValue(_ text: String) -> some View {
        Text(text).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
    }

    private var trends: some View {
        let memoryPeak = Double(trend.memory.max() ?? 0)
        return HStack(spacing: 8) {
            trendChart("CPU", values: trend.cpu.map { $0 / max(100, trend.cpu.max() ?? 0) }, color: .blue,
                       peak: trend.cpu.max().map(formatCPU))
            trendChart("GPU", values: trend.gpu.map { $0 / max(100, trend.gpu.max() ?? 0) }, color: .teal,
                       peak: trend.gpu.max().map(formatGPU))
            trendChart(String(localized: "Memory"), values: trend.memory.map { memoryPeak > 0 ? Double($0) / memoryPeak : 0 }, color: .purple,
                       peak: trend.memory.max().map(Fmt.bytes))
        }
    }

    private func trendChart(_ title: String, values: [Double], color: Color, peak: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 2)
                if let peak {
                    Text("max \(peak)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            Sparkline(values: values, capacity: ProcessTrend.length, color: color)
                .frame(height: 34)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
        }
        .help("Since the window opened, the last 2 minutes at most")
    }

    // MARK: - Selected process

    private func processDetail(_ process: ProcessUsage) -> some View {
        let ownedByMe = process.uid == getuid()
        let arguments = cachedArguments?.pid == process.id ? cachedArguments?.values ?? [] : []
        return VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                detailRow("PID", "\(process.id)")
                detailRow(String(localized: "User"), Self.userName(process.uid))
                detailRow(String(localized: "Started"), process.startedAt.map {
                    String(localized: "\(Fmt.uptime(Date.now.timeIntervalSince($0))) ago · \($0.formatted(date: .abbreviated, time: .shortened))")
                } ?? "—")
                detailRow(String(localized: "Launched by"), parentChain(process))
            }
            .font(.caption)
            Text(arguments.isEmpty
                 ? (ownedByMe ? String(localized: "Unreadable command line") : String(localized: "Command line visible to its owner only (\(Self.userName(process.uid)))"))
                 : arguments.joined(separator: " "))
                .font(.caption.monospaced())
                .foregroundStyle(arguments.isEmpty ? .secondary : .primary)
                .lineLimit(5)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
            HStack(spacing: 8) {
                Button("Terminate", systemImage: "stop.circle") { pending = .terminate(process, force: false) }
                    .help("Asks the process to quit (SIGTERM)")
                Button("Force Quit", systemImage: "bolt.circle") { pending = .terminate(process, force: true) }
                    .help("Stops the process at once (SIGKILL)")
            }
            .controlSize(.small)
            .disabled(!ownedByMe || process.id == getpid())
            .help(ownedByMe ? "" : String(localized: "Another user's process: macOS does not allow ending it from here"))
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
        }
    }

    /// "zsh ← claude ← ghostty", up to launchd.
    private func parentChain(_ process: ProcessUsage) -> String {
        var names: [String] = []
        var parent = process.parent
        var seen: Set<pid_t> = [process.id]
        while parent > 1, !seen.contains(parent), names.count < 6 {
            seen.insert(parent)
            guard let next = processes[parent] else {
                names.append("PID \(parent)")
                break
            }
            names.append(next.name)
            parent = next.parent
        }
        if parent == 1 || process.parent == 1 { names.append("launchd") }
        return names.isEmpty ? "—" : names.joined(separator: " ← ")
    }

    private static func userName(_ uid: uid_t) -> String {
        guard let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return "uid \(uid)" }
        return String(cString: name)
    }

    // MARK: - Actions

    private var confirmationTitle: String {
        switch pending {
        case .terminate(let process, let force): force ? String(localized: "Force “\(process.name)” to quit?") : String(localized: "Terminate “\(process.name)”?")
        case .quitApp: String(localized: "Quit \(group.name)?")
        case .shutDownSimulator(let simulator): String(localized: "Shut down \(simulator.name)?")
        case nil: ""
        }
    }

    private func confirmationButton(_ action: PendingAction) -> String {
        switch action {
        case .terminate(_, let force): force ? String(localized: "Force Quit") : String(localized: "Terminate")
        case .quitApp: String(localized: "Quit")
        case .shutDownSimulator: String(localized: "Shut Down")
        }
    }

    private func confirmationMessage(_ action: PendingAction) -> String {
        switch action {
        case .terminate(let process, let force):
            force ? String(localized: "PID \(process.id). The process stops at once, without saving anything.")
                : String(localized: "PID \(process.id). The process is asked to quit and can save before it closes.")
        case .quitApp: String(localized: "The app quits as with ⌘Q: it may ask to save.")
        case .shutDownSimulator: String(localized: "The simulator's apps are closed and its memory is freed.")
        }
    }

    private func perform(_ action: PendingAction) {
        switch action {
        case .terminate(let process, let force):
            feedback = ProcessControl.terminate(process.id, force: force) ?? String(localized: "Signal sent to \(process.name) (PID \(process.id)).")
        case .quitApp:
            let apps = group.processes.compactMap { NSRunningApplication(processIdentifier: $0.id) }
                .filter { $0.activationPolicy == .regular }
            feedback = apps.isEmpty ? String(localized: "\(group.name) is no longer running.") : apps.allSatisfy { $0.terminate() }
                ? String(localized: "Asked \(group.name) to quit.") : String(localized: "\(group.name) refused to quit.")
        case .shutDownSimulator(let simulator):
            monitor.shutDown([simulator])
            feedback = String(localized: "Shutting down \(simulator.name)…")
        }
    }
}
