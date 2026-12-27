import SwiftUI

/// History curve aligned right: the latest point touches the right edge.
/// Rendered in a single Canvas pass (half the GPU layers and zero intermediate `[CGPoint]` allocations).
struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, capacity > 1, size.width > 0, size.height > 2 else { return }
            let step = size.width / CGFloat(capacity - 1)
            let startX = size.width - step * CGFloat(values.count - 1)
            // Top margin so the stroke is not clipped at 100%.
            let height = size.height - 2

            var stroke = Path()
            var area = Path()
            area.move(to: CGPoint(x: startX, y: size.height))
            for (index, raw) in values.enumerated() {
                let point = CGPoint(x: startX + step * CGFloat(index), y: size.height - height * min(max(raw, 0), 1))
                area.addLine(to: point)
                if index == 0 {
                    stroke.move(to: point)
                } else {
                    stroke.addLine(to: point)
                }
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.closeSubpath()

            let gradient = Gradient(colors: [color.opacity(0.45), color.opacity(0.05)])
            context.fill(area, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(stroke, with: .color(color.opacity(0.9)),
                           style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}
