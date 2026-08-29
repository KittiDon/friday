import SwiftUI

/// A thin horizontal meter. Used for CPU, memory, disk and fan load.
struct MeterBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(tint)
                    .frame(width: max(2, geometry.size.width * clamped))
            }
        }
        .frame(height: height)
    }

    private var clamped: Double { min(max(fraction, 0), 1) }
}

/// A filled sparkline over a fixed 0...1 range, or an auto-scaled one.
struct Sparkline: View {
    let values: [Double]
    var tint: Color = .accentColor
    /// When nil the line scales to its own range, which suits temperature.
    var range: ClosedRange<Double>? = 0...1

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                shape(in: geometry.size, closed: true)
                    .fill(gradient)
                shape(in: geometry.size, closed: false)
                    .stroke(tint, style: .init(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(
            colors: [tint.opacity(0.30), tint.opacity(0.02)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var bounds: ClosedRange<Double> {
        if let range { return range }
        let low = values.min() ?? 0
        let high = values.max() ?? 1
        // Keep a little headroom so a flat line does not sit on the edge.
        return low == high ? (low - 1)...(high + 1) : (low - 1)...(high + 1)
    }

    private func shape(in size: CGSize, closed: Bool) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }

        let bounds = bounds
        let span = bounds.upperBound - bounds.lowerBound
        let stepX = size.width / CGFloat(values.count - 1)

        func point(_ index: Int) -> CGPoint {
            let normalized = span > 0 ? (values[index] - bounds.lowerBound) / span : 0
            let y = size.height * (1 - CGFloat(min(max(normalized, 0), 1)))
            return CGPoint(x: CGFloat(index) * stepX, y: y)
        }

        path.move(to: point(0))
        for index in 1..<values.count { path.addLine(to: point(index)) }

        if closed {
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            path.closeSubpath()
        }
        return path
    }
}

/// Section title inside the panel.
struct SectionHeader: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.6)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// A label with a right-aligned value, the panel's basic building block.
struct StatRow: View {
    let label: String
    let value: String
    var tint: Color?

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint ?? .primary)
        }
    }
}

/// Rounded container that groups one section of the panel.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }
}
