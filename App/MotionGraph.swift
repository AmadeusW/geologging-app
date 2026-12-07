import SwiftUI
import GeoLogCore

/// Live scrolling roughness graph for the Accelerometer panel. Now is at the right edge;
/// readings scroll left and fall off after `duration` seconds. y is RMS in m/s^2 from 0 up to
/// `max(2, 1.2 x the largest visible value)`. Orange line + faint fill = current RMS, red =
/// recent-period RMS (drops when the period restarts). Fills its frame.
struct MotionGraph: View {
    let readings: [MotionReading]   // oldest first, `systemUptime` clock
    var duration: TimeInterval = 10

    private static let minCeiling = 2.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            Canvas { context, size in
                draw(in: &context, size: size, now: ProcessInfo.processInfo.systemUptime)
            }
        }
        .accessibilityLabel("Road roughness over the last \(Int(duration)) seconds")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let cutoff = now - duration
        // Keep one reading past the left edge so the line runs off-screen instead of popping.
        let start = readings.lastIndex(where: { $0.time < cutoff }) ?? readings.startIndex
        let visible = readings[start...]
        let top = max(Self.minCeiling, 1.2 * (visible.map { max($0.rms, $0.recentRMS ?? 0) }.max() ?? 0))
        let y = { (v: Double) in size.height * (1 - min(1, max(0, v / top))) }
        let x = { (time: TimeInterval) in size.width * (1 - (now - time) / max(duration, 0.1)) }

        let step = top > 8 ? 4.0 : (top > 4 ? 2.0 : 1.0)
        var gridValue = step
        while gridValue < top {
            let gy = y(gridValue)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: gy))
            line.addLine(to: CGPoint(x: size.width, y: gy))
            context.stroke(line, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
            context.draw(
                Text(String(format: "%.0f", gridValue)).font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.35)),
                at: CGPoint(x: 2, y: gy - 1), anchor: .bottomLeading)
            gridValue += step
        }

        guard visible.count > 1 else { return }

        func line(_ value: (MotionReading) -> Double?, step: Bool = false) -> Path {
            var path = Path()
            var previous: CGPoint?
            for r in visible {
                guard let v = value(r) else { previous = nil; continue }
                let p = CGPoint(x: x(r.time), y: y(v))
                if let previous {
                    if step { path.addLine(to: CGPoint(x: p.x, y: previous.y)) }
                    path.addLine(to: p)
                } else {
                    path.move(to: p)
                }
                previous = p
            }
            return path
        }

        let current = line(\.rms)
        var area = current
        if let first = visible.first, let last = visible.last {
            area.addLine(to: CGPoint(x: x(last.time), y: size.height))
            area.addLine(to: CGPoint(x: x(first.time), y: size.height))
            area.closeSubpath()
        }
        context.clip(to: Path(CGRect(origin: .zero, size: size)))
        context.fill(area, with: .color(.orange.opacity(0.15)))
        context.stroke(current, with: .color(.orange),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        context.stroke(line(\.recentRMS, step: true), with: .color(.red), lineWidth: 1.5)
    }
}

#Preview {
    let now = ProcessInfo.processInfo.systemUptime
    let readings = (0..<100).map { i in
        MotionReading(time: now - 10 + Double(i) / 10,
                      rms: 1.5 + 1.2 * abs(sin(Double(i) / 9)), recentRMS: 2)
    }
    return MotionGraph(readings: readings)
        .frame(height: 160)
        .background(.black)
        .preferredColorScheme(.dark)
}
