import SwiftUI

enum DashboardColor {
    static let blue = Color(nsColor: .systemBlue)
    static let violet = Color(nsColor: .systemIndigo)
    static let green = Color(nsColor: .systemGreen)
    static let teal = Color(nsColor: .systemTeal)
    static let orange = Color(nsColor: .systemOrange)
}

struct MeterBar: View {
    let fraction: Double
    let color: Color
    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.09)).overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, fraction)))
            }
        }.frame(height: 6).accessibilityHidden(true)
    }
}

// One drawing pass per chart. A reading keeps the two directions and their time together.
struct TrendLine: View {
    let samples: [Reading]
    let color: Color
    var second: Color?
    var percentScale = true
    var height: CGFloat = 48
    var format: (Double) -> String = percent
    @State private var cursor: Int?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        GeometryReader { proxy in
            let count = samples.count
            let index = cursor ?? -1
            let dashed = differentiate
            Canvas { ctx, size in
                let h = size.height - 6
                let w = size.width - 6
                let peak =
                    percentScale
                    ? 1
                    : max(1, samples.reduce(0.0) { max($0, $1.value, $1.secondary ?? 0) } * 1.08)
                for step in 0...2 {
                    var rule = Path()
                    let y = 3 + h * CGFloat(step) / 2
                    rule.move(to: CGPoint(x: 0, y: y))
                    rule.addLine(to: CGPoint(x: size.width, y: y))
                    ctx.stroke(
                        rule, with: .color(.primary.opacity(0.10)),
                        style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                }
                guard count > 0 else { return }
                let dx = w / CGFloat(max(1, count - 1))
                if samples.indices.contains(index) {
                    let x = 3 + dx * CGFloat(index)
                    ctx.fill(
                        Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                        with: .color(.secondary))
                }
                func draw(_ tint: Color, alternate: Bool) {
                    func point(_ i: Int) -> CGPoint {
                        let value = alternate ? samples[i].secondary ?? 0 : samples[i].value
                        return CGPoint(
                            x: 3 + dx * CGFloat(i), y: 3 + h * (1 - min(1, max(0, value / peak))))
                    }
                    var line = Path()
                    line.move(to: point(0))
                    for i in 1..<count { line.addLine(to: point(i)) }
                    var area = line
                    area.addLine(to: CGPoint(x: point(count - 1).x, y: size.height))
                    area.addLine(to: CGPoint(x: 3, y: size.height))
                    area.closeSubpath()
                    ctx.fill(
                        area,
                        with: .linearGradient(
                            Gradient(colors: [tint.opacity(0.25), tint.opacity(0.015)]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: 0, y: size.height)))
                    ctx.stroke(
                        line, with: .color(tint),
                        style: StrokeStyle(
                            lineWidth: 1.8, lineCap: .round, lineJoin: .round,
                            dash: alternate && dashed ? [4, 4] : []))
                    let mark = point(samples.indices.contains(index) ? index : count - 1)
                    ctx.fill(
                        Path(
                            ellipseIn: CGRect(x: mark.x - 2.5, y: mark.y - 2.5, width: 5, height: 5)
                        ),
                        with: .color(tint))
                }
                draw(color, alternate: false)
                if let second { draw(second, alternate: true) }
            }
            .overlay(alignment: .top) {
                if samples.indices.contains(index) {
                    let sample = samples[index]
                    HStack(spacing: 5) {
                        Text(sample.time, format: .dateTime.hour().minute().second())
                        if second != nil { Image(systemName: "arrow.down").foregroundStyle(color) }
                        Text(format(sample.value)).fontWeight(.semibold)
                        if let other = sample.secondary {
                            Image(systemName: "arrow.up").foregroundStyle(second ?? color)
                            Text(format(other)).fontWeight(.semibold)
                        }
                    }
                    .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.78)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(MenuSurface.base, in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    let ratio = min(1, max(0, (point.x - 3) / max(1, proxy.size.width - 6)))
                    let nearest = Int((ratio * CGFloat(max(0, count - 1))).rounded())
                    if nearest != cursor { cursor = nearest }
                } else {
                    cursor = nil
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct RateCard: View {
    let first: String
    let second: String
    let samples: [Reading]
    let rates: (Double, Double)?
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                value(first, rates?.0, "arrow.down", DashboardColor.blue)
                Divider().frame(height: 38)
                value(second, rates?.1, "arrow.up", DashboardColor.green)
            }
            TrendLine(
                samples: samples, color: DashboardColor.blue, second: DashboardColor.green,
                percentScale: false, height: 66, format: speed)
        }.toolGroup("")
    }

    private func value(_ name: String, _ amount: Double?, _ symbol: String, _ tint: Color)
        -> some View
    {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol).fontWeight(.bold).foregroundStyle(tint)
                Text(localized(name)).foregroundStyle(.secondary)
            }.font(.subheadline.weight(.medium))
            Text(amount.map(speed) ?? "—")
                .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}
