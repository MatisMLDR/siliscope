import ServiceManagement
import SwiftUI

struct HeaderBar: View {
    @Bindable var monitor: SystemMonitor
    var openProcesses: @MainActor () -> Void = {}
    var openHistory: @MainActor (HistoryMetric?) -> Void = { _ in }
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var language = AppLanguage.current

    var body: some View {
        HStack(spacing: 8) {
            chip(monitor.chipName, symbol: "cpu")
            chip(Fmt.uptime(monitor.uptime), symbol: "clock")
                .help("Time since startup")
            Spacer(minLength: 0)
            Menu {
                Button("History…") { openHistory(nil) }
                Button("All Processes…", action: openProcesses)
                Divider()
                Picker("CPU and GPU percentages", selection: $monitor.percentScale) {
                    Text(String(localized: "Out of \(Fmt.percent(1))")).tag(PercentScale.total)
                    Text(perCoreLabel).tag(PercentScale.perCore)
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Menu Bar", selection: $monitor.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Language", selection: $language) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                Divider()
                Toggle("Refresh while the panel is closed", isOn: $monitor.backgroundRefreshEnabled)
                    .disabled(monitor.menuBarStyle.showsReadings)
                    .help(monitor.menuBarStyle.showsReadings
                          ? String(localized: "The menu bar readings already refresh every 2 seconds.")
                          : String(localized: "Reads the system stats every 10 seconds in the background."))
                Toggle("Open at Login", isOn: $launchAtLogin)
                Divider()
                Button("Quit Siliscope") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 14, height: 14)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .fixedSize()
        }
        .onChange(of: launchAtLogin) { _, enabled in
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
        .onChange(of: language) { _, language in
            language.applyAndRelaunch()
        }
    }

    /// "Per core (max CPU 1,800%, GPU 2,000%)": the maximum on this Mac.
    private var perCoreLabel: String {
        let chip = monitor.chip
        var maxima = ["CPU \(Fmt.percent(1, scale: chip.cpuCores))"]
        if let gpuCores = chip.gpuCores { maxima.append("GPU \(Fmt.percent(1, scale: gpuCores))") }
        return String(localized: "Per core (max \(maxima.joined(separator: ", ")))")
    }

    private func chip(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
    }
}
