import SwiftUI
import GeoLogCore

/// Live scrolling loudness graph for the Microphone panel. Now is at the right edge; readings
/// scroll left and fall off after `duration` seconds. y is dBFS (-80 at the bottom, 0 at the
/// top). Same series and colours as the rows below it: orange line + faint fill = current
/// loudness, red = recent max, yellow = median (both drop when the recent period restarts).
/// Fills its frame.
struct SoundGraph: View {
    let readings: [SoundReading]   // oldest first, `systemUptime` clock
    var duration: TimeInterval = 10

    private static let minDB = -80.0
    private static let gridDBs: [Double] = [-20, -40, -60]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            Canvas { context, size in
                draw(in: &context, size: size, now: ProcessInfo.processInfo.systemUptime)
            }
        }
        .accessibilityLabel("Loudness over the last \(Int(duration)) seconds")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, now: TimeInterval) {
        let y = { (db: Double) in size.height * (1 - LevelMeter.fraction(db, minDB: Self.minDB)) }
        let x = { (time: TimeInterval) in size.width * (1 - (now - time) / max(duration, 0.1)) }

        // Grid
        for db in Self.gridDBs {
            let gy = y(db)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: gy))
            line.addLine(to: CGPoint(x: size.width, y: gy))
            context.stroke(line, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
            context.draw(
                Text("\(Int(db))").font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.35)),
                at: CGPoint(x: 2, y: gy - 1), anchor: .bottomLeading)
        }

        // Keep one reading past the left edge so the line runs off-screen instead of popping.
        let cutoff = now - duration
        let start = readings.lastIndex(where: { $0.time < cutoff }) ?? readings.startIndex
        let visible = readings[start...]
        guard visible.count > 1 else { return }

        /// Polyline through the readings; `step` holds each value until the next reading (for the
        /// stats, which change in jumps). Readings without a value break the line.
        func line(_ value: (SoundReading) -> Double?, step: Bool = false) -> Path {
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

        let average = line(\.average)
        var area = average
        if let first = visible.first, let last = visible.last {
            area.addLine(to: CGPoint(x: x(last.time), y: size.height))
            area.addLine(to: CGPoint(x: x(first.time), y: size.height))
            area.closeSubpath()
        }
        context.clip(to: Path(CGRect(origin: .zero, size: size)))
        context.fill(area, with: .color(.orange.opacity(0.15)))
        context.stroke(average, with: .color(.orange),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        context.stroke(line(\.median, step: true), with: .color(.yellow), lineWidth: 1.5)
        context.stroke(line(\.max, step: true), with: .color(.red), lineWidth: 1.5)
    }
}

#Preview {
    let now = ProcessInfo.processInfo.systemUptime
    let readings = (0..<120).map { i in
        let t = now - 10 + Double(i) / 12
        let avg = -50 + 15 * sin(Double(i) / 8)
        return SoundReading(time: t, average: avg, median: -52, max: -36)
    }
    return SoundGraph(readings: readings)
        .frame(height: 160)
        .background(.black)
        .preferredColorScheme(.dark)
}
