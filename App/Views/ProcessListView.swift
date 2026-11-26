import AppKit
import SwiftUI

struct ProcessListView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case cpu, memory
        var id: Self { self }

        var label: String {
            switch self {
            case .cpu: "CPU"
            case .memory: String(localized: "Memory")
            }
        }
    }

    static let maximumRows = 6

    let apps: [AppUsage]
    /// Fewer rows while the panel lists simulators, so it keeps its height.
    var rowCount = maximumRows
    var openProcesses: (@MainActor () -> Void)?
    @State private var sort: Sort = .cpu

    private var top: [AppUsage] {
        let sorted = switch sort {
        case .cpu: apps.sorted { $0.cpu > $1.cpu }
        case .memory: apps.sorted { $0.memory > $1.memory }
        }
        return Array(sorted.prefix(rowCount))
    }

    var body: some View {
        let top = top
        // Bar scale: the biggest app, with a floor of one full core for CPU.
        let scale = switch sort {
        case .cpu: max(top.first?.cpu ?? 0, 100)
        case .memory: Double(max(top.first?.memory ?? 0, 1))
        }

        VStack(spacing: 6) {
            Picker("Sort by", selection: $sort) {
                ForEach(Sort.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.bottom, 2)

            if top.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: 60)
            } else {
                ForEach(top) { app in
                    ProcessRow(
                        app: app,
                        value: sort == .cpu ? Fmt.corePercent(app.cpu) : Fmt.bytes(app.memory),
                        fraction: (sort == .cpu ? app.cpu : Double(app.memory)) / scale
                    )
                }
            }

            if let openProcesses {
                Button(action: openProcesses) {
                    Label("All Processes…", systemImage: "list.bullet.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .help("Everything running on the Mac, background included, with the details of each process")
                .padding(.top, 2)
            }
        }
        .animation(.snappy, value: top.map(\.id))
        .glassBlock()
    }
}

private struct ProcessRow: View {
    let app: AppUsage
    let value: String
    let fraction: Double

    var body: some View {
        HStack(spacing: 8) {
            icon
                .frame(width: 18, height: 18)
            Text(app.name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.callout)
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background {
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LoadLevel(fraction: fraction).color.opacity(0.18))
                    .frame(width: max(proxy.size.width * min(max(fraction, 0), 1), 0))
                    .animation(.easeOut(duration: 0.4), value: fraction)
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let path = app.bundlePath {
            Image(nsImage: IconCache.icon(forBundle: path))
                .resizable()
        } else {
            Image(systemName: "gearshape.2")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
enum IconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(forBundle path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }
}
