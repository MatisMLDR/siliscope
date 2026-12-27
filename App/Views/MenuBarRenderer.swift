import AppKit

/// Draws the status item for each `MenuBarStyle`. Every image is a template: macOS tints it for a light
/// or dark menu bar and for the pressed state, as it does for any menu bar icon. The width of a style
/// never changes with the readings, so the icons next to it never move.
@MainActor
enum MenuBarRenderer {
    /// Captures everything that affects the rendered status item image so `AppDelegate` skips redundant
    /// redraws and `NSStatusItem` replicant updates when the visible text or curve has not changed.
    struct CacheKey: Equatable {
        let style: MenuBarStyle
        let hasFans: Bool
        let throttled: Bool
        let primary: String
        let secondary: String
        let graphSignature: [UInt8]
    }

    private static let glyphSize = NSSize(width: 18, height: 18)

    private static let glyph: NSImage? = {
        let image = NSImage(named: "MenuBarIcon")
        image?.isTemplate = true
        image?.size = glyphSize
        return image
    }()

    /// Thermometer drawn on the glyph while a Mac without fans is throttled: 6 × 9 pt, small enough to keep
    /// the glyph's trace readable.
    private static let badge: NSImage? = NSImage(systemSymbolName: "thermometer.high", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 6, weight: .heavy))
    /// Column for the thermometer in the styles without a glyph, on a Mac without fans only. Always there
    /// on such a Mac, empty when it is not throttled: the width does not depend on the readings.
    private static let badgeColumn: CGFloat = 9

    /// Cached fonts, text attributes and fixed widths: measured once instead of on every 2 s reading.
    private static let cpuAttributes: [NSAttributedString.Key: Any] = textAttributes(
        NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    )
    private static let cpuWidest: CGFloat = (Fmt.percent(1) as NSString).size(withAttributes: cpuAttributes).width

    private static let stackAttributes: [NSAttributedString.Key: Any] = textAttributes(
        NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    )
    private static let stackLabelWidth: CGFloat = max(
        ("CPU" as NSString).size(withAttributes: stackAttributes).width,
        ("RAM" as NSString).size(withAttributes: stackAttributes).width
    )
    private static let stackValueWidth: CGFloat = (Fmt.percent(1) as NSString).size(withAttributes: stackAttributes).width

    private static let graphLabelAttributes: [NSAttributedString.Key: Any] = textAttributes(
        NSFont.systemFont(ofSize: 7, weight: .bold)
    )

    private static let cachedThrottledGlyph: NSImage = template(width: glyphSize.width, height: glyphSize.height) { rect in
        drawGlyph(in: rect, throttled: true)
    }

    static func cacheKey(for monitor: SystemMonitor) -> CacheKey {
        let throttled = showsThrottling(monitor)
        switch monitor.menuBarStyle {
        case .icon:
            return CacheKey(style: .icon, hasFans: monitor.hasFans, throttled: throttled,
                            primary: "", secondary: "", graphSignature: [])
        case .cpu:
            let text = monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"
            return CacheKey(style: .cpu, hasFans: monitor.hasFans, throttled: throttled,
                            primary: text, secondary: "", graphSignature: [])
        case .stack:
            let cpu = monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"
            let ram = monitor.hasSample ? Fmt.percent(monitor.memory.fraction) : "—"
            return CacheKey(style: .stack, hasFans: monitor.hasFans, throttled: throttled,
                            primary: cpu, secondary: ram, graphSignature: [])
        case .graphs:
            // Quantize the visible ~19 points of each sparkline to half-pixel buckets (0...20).
            var sig: [UInt8] = []
            sig.reserveCapacity(60)
            for series in [monitor.cpuHistory, monitor.memoryHistory, monitor.gpuHistory] {
                let recent = series.suffix(20)
                sig.append(UInt8(recent.count))
                for v in recent {
                    sig.append(UInt8((min(max(v, 0), 1) * 20).rounded()))
                }
            }
            return CacheKey(style: .graphs, hasFans: monitor.hasFans, throttled: throttled,
                            primary: "", secondary: "", graphSignature: sig)
        }
    }

    static func image(for monitor: SystemMonitor) -> NSImage? {
        image(for: monitor, throttled: showsThrottling(monitor))
    }

    /// `throttled` apart from the readings, so the checks can compare both widths.
    static func image(for monitor: SystemMonitor, throttled: Bool) -> NSImage? {
        let column = monitor.hasFans ? 0 : badgeColumn
        switch monitor.menuBarStyle {
        case .icon: return throttled ? cachedThrottledGlyph : glyph
        case .cpu: return cpuImage(monitor, throttled: throttled)
        case .stack: return stackImage(monitor, column: column, throttled: throttled)
        case .graphs: return graphsImage(monitor, column: column, throttled: throttled)
        }
    }

    /// Mac without fans slowed down by heat, readings still coming in: an old state is never shown.
    static func showsThrottling(_ monitor: SystemMonitor) -> Bool {
        !monitor.hasFans && monitor.isSamplingSystem && monitor.hasSample
            && monitor.throttling.level?.isThrottling == true
    }

    /// "Siliscope — CPU 23% · RAM 61% · GPU 4% · Throttling: Active (4 min)"
    static func toolTip(for monitor: SystemMonitor) -> String {
        var parts: [String] = []
        if monitor.menuBarStyle.showsReadings, monitor.hasSample {
            parts = ["CPU \(Fmt.percent(monitor.cpu.total))", "RAM \(Fmt.percent(monitor.memory.fraction))"]
            if let gpu = monitor.gpu { parts.append("GPU \(Fmt.percent(gpu))") }
        }
        if showsThrottling(monitor), let level = monitor.throttling.level {
            let episode = monitor.throttling.episode.map { " (\(Fmt.observedDuration($0)))" } ?? ""
            parts.append(String(localized: "Throttling: \(level.label)\(episode)"))
        }
        return parts.isEmpty ? "Siliscope" : "Siliscope — " + parts.joined(separator: " · ")
    }

    // MARK: - Styles

    /// The glyph, then the CPU usage in the menu bar's font. The width fits "100%"; the value is aligned
    /// right so a shorter one leaves no blank after it, at the item's edge.
    private static func cpuImage(_ monitor: SystemMonitor, throttled: Bool) -> NSImage {
        let attributes = cpuAttributes
        let text = monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"
        let textSize = (text as NSString).size(withAttributes: attributes)
        let gap: CGFloat = 4
        let width = ceil(glyphSize.width + gap + cpuWidest)
        let height = glyphSize.height
        return template(width: width, height: height) { _ in
            drawGlyph(in: CGRect(origin: .zero, size: glyphSize), throttled: throttled)
            (text as NSString).draw(at: CGPoint(x: width - textSize.width, y: (height - textSize.height) / 2),
                                    withAttributes: attributes)
        }
    }

    /// "CPU 23%" over "RAM 61%", values aligned right.
    private static func stackImage(_ monitor: SystemMonitor, column: CGFloat, throttled: Bool) -> NSImage {
        let attributes = stackAttributes
        let rows = [
            ("CPU", monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"),
            ("RAM", monitor.hasSample ? Fmt.percent(monitor.memory.fraction) : "—")
        ]
        let width = ceil(column + stackLabelWidth + 4 + stackValueWidth)
        let lineHeight: CGFloat = 11
        return template(width: width, height: lineHeight * 2) { rect in
            if throttled { drawBadge(inColumn: column, height: rect.height) }
            for (index, row) in rows.enumerated() {
                let top = CGFloat(index) * lineHeight
                let valueSize = (row.1 as NSString).size(withAttributes: attributes)
                let y = top + (lineHeight - valueSize.height) / 2
                (row.0 as NSString).draw(at: CGPoint(x: column, y: y), withAttributes: attributes)
                (row.1 as NSString).draw(at: CGPoint(x: width - valueSize.width, y: y), withAttributes: attributes)
            }
        }
    }

    /// Three small history graphs under their names: CPU, RAM, GPU. One point per reading, newest on the right.
    private static func graphsImage(_ monitor: SystemMonitor, column: CGFloat, throttled: Bool) -> NSImage {
        let series = [("CPU", monitor.cpuHistory), ("RAM", monitor.memoryHistory), ("GPU", monitor.gpuHistory)]
        let attributes = graphLabelAttributes
        let chartWidth: CGFloat = 22, gap: CGFloat = 4, height: CGFloat = 22, labelHeight: CGFloat = 8
        let width = column + CGFloat(series.count) * chartWidth + CGFloat(series.count - 1) * gap
        return template(width: width, height: height) { _ in
            if throttled { drawBadge(inColumn: column, height: height) }
            for (index, (name, values)) in series.enumerated() {
                let x = column + CGFloat(index) * (chartWidth + gap)
                let labelSize = (name as NSString).size(withAttributes: attributes)
                (name as NSString).draw(at: CGPoint(x: x + (chartWidth - labelSize.width) / 2, y: (labelHeight - labelSize.height) / 2),
                                        withAttributes: attributes)
                let frame = CGRect(x: x + 0.5, y: labelHeight + 1.5, width: chartWidth - 1, height: height - labelHeight - 2)
                drawChart(values, in: frame)
            }
        }
    }

    /// A light outline, then the history as a filled area.
    private static func drawChart(_ values: [Double], in frame: CGRect) {
        let outline = NSBezierPath(roundedRect: frame, xRadius: 2.5, yRadius: 2.5)
        outline.lineWidth = 1
        NSColor.black.withAlphaComponent(0.45).setStroke()
        outline.stroke()

        let plot = frame.insetBy(dx: 1.5, dy: 1.5)
        let points = Int(plot.width)
        let recent = values.suffix(points + 1)
        guard recent.count > 1 else { return }
        let step = plot.width / CGFloat(points)
        let startX = plot.maxX - CGFloat(recent.count - 1) * step
        // Flipped image: y grows downwards, so a full reading reaches plot.minY.
        let area = NSBezierPath()
        area.move(to: CGPoint(x: startX, y: plot.maxY))
        for (index, raw) in recent.enumerated() {
            let value = min(max(raw, 0), 1)
            area.line(to: CGPoint(x: startX + CGFloat(index) * step, y: plot.maxY - CGFloat(value) * plot.height))
        }
        area.line(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.close()
        NSColor.black.setFill()
        area.fill()
    }

    // MARK: - Drawing

    /// The glyph, and when throttled a thermometer in its lower right corner, cut out of the glyph so
    /// both stay legible once macOS tints them.
    private static func drawGlyph(in rect: CGRect, throttled: Bool) {
        glyph?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        guard throttled, let badge else { return }
        let frame = CGRect(x: rect.maxX - badge.size.width, y: rect.maxY - badge.size.height,
                           width: badge.size.width, height: badge.size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        NSColor.black.setFill()
        NSBezierPath(roundedRect: frame.insetBy(dx: -1, dy: -1), xRadius: 2.5, yRadius: 2.5).fill()
        NSGraphicsContext.restoreGraphicsState()
        badge.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The thermometer alone, centered in the leading column.
    private static func drawBadge(inColumn column: CGFloat, height: CGFloat) {
        guard column > 0, let badge else { return }
        let frame = CGRect(x: (column - 2 - badge.size.width) / 2, y: (height - badge.size.height) / 2,
                           width: badge.size.width, height: badge.size.height)
        badge.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func textAttributes(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.black]
    }

    /// A flipped template image: drawn in black, tinted by macOS.
    private static func template(width: CGFloat, height: CGFloat, draw: @escaping (CGRect) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: true) { rect in
            draw(rect)
            return true
        }
        image.isTemplate = true
        return image
    }
}
