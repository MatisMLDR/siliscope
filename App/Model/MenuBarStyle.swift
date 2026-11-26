import Foundation

/// What the status item shows, chosen in the panel's ⋯ menu.
enum MenuBarStyle: String, CaseIterable, Identifiable, Sendable {
    /// The Siliscope glyph alone.
    case icon
    /// The glyph and the CPU usage: "23%".
    case cpu
    /// CPU and RAM usage on two small lines.
    case stack
    /// Three small history graphs: CPU, RAM and GPU.
    case graphs

    var id: Self { self }

    /// Every style but the icon needs readings while the panel is closed.
    var showsReadings: Bool { self != .icon }

    var label: String {
        switch self {
        case .icon: String(localized: "Icon Only")
        case .cpu: String(localized: "Icon and CPU")
        case .stack: String(localized: "CPU and RAM")
        case .graphs: String(localized: "CPU, RAM and GPU Graphs")
        }
    }
}
