import SwiftUI

/// History curve aligned right: the latest point touches the right edge.
struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    let color: Color

    var body: some View {
        ZStack {
            SparklineShape(values: values, capacity: capacity, closed: true)
                .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            SparklineShape(values: values, capacity: capacity, closed: false)
                .stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .animation(.linear(duration: 0.3), value: values)
    }
}

private struct SparklineShape: Shape {
    let values: [Double]
    let capacity: Int
    let closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, capacity > 1 else { return path }
        let step = rect.width / CGFloat(capacity - 1)
        let startX = rect.maxX - step * CGFloat(values.count - 1)
        // Top margin so the stroke is not clipped at 100%.
        let height = rect.height - 2
        let points = values.enumerated().map { index, value in
            CGPoint(x: startX + step * CGFloat(index), y: rect.maxY - height * min(max(value, 0), 1))
        }
        path.addLines(points)
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: startX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
