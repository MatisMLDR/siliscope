import AppKit

/// Draws the status item for each `MenuBarStyle`. Every image is a template: macOS tints it for a light
/// or dark menu bar and for the pressed state, as it does for any menu bar icon. The width of a style
/// never changes with the readings, so the icons next to it never move.
@MainActor
enum MenuBarRenderer {
    private static let glyphSize = NSSize(width: 18, height: 18)

    private static let glyph: NSImage? = {
        let image = NSImage(named: "MenuBarIcon")
        image?.isTemplate = true
        image?.size = glyphSize
        return image
    }()

    static func image(for monitor: SystemMonitor) -> NSImage? {
        switch monitor.menuBarStyle {
        case .icon: glyph
        case .cpu: cpuImage(monitor)
        case .stack: stackImage(monitor)
        case .graphs: graphsImage(monitor)
        }
    }

    /// "Siliscope — CPU 23% · RAM 61% · GPU 4%"
    static func toolTip(for monitor: SystemMonitor) -> String {
        guard monitor.menuBarStyle.showsReadings, monitor.hasSample else { return "Siliscope" }
        var parts = ["CPU \(Fmt.percent(monitor.cpu.total))", "RAM \(Fmt.percent(monitor.memory.fraction))"]
        if let gpu = monitor.gpu { parts.append("GPU \(Fmt.percent(gpu))") }
        return "Siliscope — " + parts.joined(separator: " · ")
    }

    // MARK: - Styles

    /// The glyph, then the CPU usage in the menu bar's font. The width fits "100%"; the value is aligned
    /// right so a shorter one leaves no blank after it, at the item's edge.
    private static func cpuImage(_ monitor: SystemMonitor) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let attributes = textAttributes(font)
        let text = monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"
        let textSize = (text as NSString).size(withAttributes: attributes)
        let widest = (Fmt.percent(1) as NSString).size(withAttributes: attributes).width
        let gap: CGFloat = 4
        let width = ceil(glyphSize.width + gap + widest)
        let height = glyphSize.height
        let glyph = glyph
        return template(width: width, height: height) { _ in
            glyph?.draw(in: CGRect(origin: .zero, size: glyphSize), from: .zero, operation: .sourceOver,
                        fraction: 1, respectFlipped: true, hints: nil)
            (text as NSString).draw(at: CGPoint(x: width - textSize.width, y: (height - textSize.height) / 2),
                                    withAttributes: attributes)
        }
    }

    /// "CPU 23%" over "RAM 61%", values aligned right.
    private static func stackImage(_ monitor: SystemMonitor) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let attributes = textAttributes(font)
        let rows = [
            ("CPU", monitor.hasSample ? Fmt.percent(monitor.cpu.total) : "—"),
            ("RAM", monitor.hasSample ? Fmt.percent(monitor.memory.fraction) : "—")
        ]
        let labelWidth = rows.map { ($0.0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        let valueWidth = (Fmt.percent(1) as NSString).size(withAttributes: attributes).width
        let width = ceil(labelWidth + 4 + valueWidth)
        let lineHeight: CGFloat = 11
        return template(width: width, height: lineHeight * 2) { _ in
            for (index, row) in rows.enumerated() {
                let top = CGFloat(index) * lineHeight
                let valueSize = (row.1 as NSString).size(withAttributes: attributes)
                let y = top + (lineHeight - valueSize.height) / 2
                (row.0 as NSString).draw(at: CGPoint(x: 0, y: y), withAttributes: attributes)
                (row.1 as NSString).draw(at: CGPoint(x: width - valueSize.width, y: y), withAttributes: attributes)
            }
        }
    }

    /// Three small history graphs under their names: CPU, RAM, GPU. One point per reading, newest on the right.
    private static func graphsImage(_ monitor: SystemMonitor) -> NSImage {
        let series = [("CPU", monitor.cpuHistory), ("RAM", monitor.memoryHistory), ("GPU", monitor.gpuHistory)]
        let attributes = textAttributes(NSFont.systemFont(ofSize: 7, weight: .bold))
        let chartWidth: CGFloat = 22, gap: CGFloat = 4, height: CGFloat = 22, labelHeight: CGFloat = 8
        let width = CGFloat(series.count) * chartWidth + CGFloat(series.count - 1) * gap
        return template(width: width, height: height) { _ in
            for (index, (name, values)) in series.enumerated() {
                let x = CGFloat(index) * (chartWidth + gap)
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
        let recent = values.suffix(points + 1).map { min(max($0, 0), 1) }
        guard recent.count > 1 else { return }
        let step = plot.width / CGFloat(points)
        let startX = plot.maxX - CGFloat(recent.count - 1) * step
        // Flipped image: y grows downwards, so a full reading reaches plot.minY.
        let area = NSBezierPath()
        area.move(to: CGPoint(x: startX, y: plot.maxY))
        for (index, value) in recent.enumerated() {
            area.line(to: CGPoint(x: startX + CGFloat(index) * step, y: plot.maxY - CGFloat(value) * plot.height))
        }
        area.line(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.close()
        NSColor.black.setFill()
        area.fill()
    }

    // MARK: - Drawing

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
