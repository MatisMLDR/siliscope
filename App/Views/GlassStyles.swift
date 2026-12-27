import SwiftUI

enum Metrics {
    static let panelWidth: CGFloat = 360
    static let panelPadding: CGFloat = 12
    static let contentWidth = panelWidth - 2 * panelPadding
    static let spacing: CGFloat = 10
    static let tileRadius: CGFloat = 22
    static let tileHeight: CGFloat = 128
    static let blockRadius: CGFloat = 20
}

enum LoadLevel {
    case calm, busy, heavy

    init(fraction: Double) {
        switch fraction {
        case ..<0.6: self = .calm
        case ..<0.85: self = .busy
        default: self = .heavy
        }
    }

    /// An almost full APFS volume slows the system down well before 100%.
    init(storageFraction: Double) {
        switch storageFraction {
        case ..<0.85: self = .calm
        case ..<0.95: self = .busy
        default: self = .heavy
        }
    }

    init(pressure: MemoryPressure) {
        switch pressure {
        case .normal: self = .calm
        case .warning: self = .busy
        case .critical: self = .heavy
        }
    }

    var color: Color {
        switch self {
        case .calm: .blue
        case .busy: .orange
        case .heavy: .red
        }
    }
}

extension View {
    /// Glass metric tile: one layout for every tile at the top.
    func metricTile<Bottom: View>(tint: Color, @ViewBuilder bottom: () -> Bottom) -> some View {
        self
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.tileHeight)
            .background(alignment: .bottom, content: bottom)
            .clipShape(.rect(cornerRadius: Metrics.tileRadius))
            .glassEffect(.regular.tint(tint.opacity(0.14)), in: .rect(cornerRadius: Metrics.tileRadius))
    }

    /// Glass content block (list, info lines).
    func glassBlock(verticalPadding: CGFloat = 8) -> some View {
        self
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, 12)
            .frame(width: Metrics.contentWidth)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.blockRadius))
    }

    /// Makes a metric tile clickable without altering its geometry or re-triggering glass blur on ticks.
    func clickableTile(action: @escaping @MainActor () -> Void) -> some View {
        modifier(ClickableTileModifier(action: action))
    }
}

private struct ClickableTileModifier: ViewModifier {
    let action: @MainActor () -> Void
    @State private var hovered = false

    func body(content: Content) -> some View {
        Button(action: action) {
            content
                .overlay {
                    if hovered {
                        RoundedRectangle(cornerRadius: Metrics.tileRadius)
                            .strokeBorder(.primary.opacity(0.22), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(TilePressStyle())
        .onHover { hovered = $0 }
    }
}

private struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.84 : 1)
    }
}
