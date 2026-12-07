import SwiftUI
import GeoLogCore

/// Accelerometer display mode: takes the map's place and shows road roughness (RMS of the
/// band-passed acceleration, m/s^2). Top: graph of the last `history.duration` seconds. Below:
/// current RMS, then the recent RMS and peak of the current `MotionPeriod`.
///
/// Service properties that change at the reading rate are only read inside the subviews.
struct MotionPanel: View {
    let motion: MotionService
    let isRecording: Bool

    var body: some View {
        ZStack {
            Color(white: 0.08)
            if let message = statusMessage {
                Label(message.text, systemImage: message.symbol)
                    .font(.headline)
                    .foregroundStyle(.gray)
                    .multilineTextAlignment(.center)
                    .padding()
            } else {
                content
            }
        }
        .preferredColorScheme(.dark)
    }

    private var statusMessage: (text: String, symbol: String)? {
        if !MotionService.isAvailable { return ("No motion sensor on this device.", "move.3d") }
        if !MotionService.isEnabled { return ("Road surface is off in iOS Settings.", "move.3d") }
        if !isRecording { return ("Start recording to measure road roughness.", "move.3d") }
        if !motion.isRunning { return ("Starting motion sensor…", "move.3d") }
        return nil
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            GraphSection(motion: motion)
                .frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
            StatsSection(motion: motion)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Reads `history` only.
private struct GraphSection: View {
    let motion: MotionService

    var body: some View {
        MotionGraph(readings: motion.history.readings, duration: motion.history.duration)
    }
}

/// Reads the current value and `period`.
private struct StatsSection: View {
    let motion: MotionService

    /// Bar full scale, m/s^2.
    private static let fullScale = 5.0

    var body: some View {
        let period = motion.period
        VStack(alignment: .leading, spacing: 6) {
            ValueRow(title: "Roughness now", value: motion.currentRMS, tint: .orange)
            ValueRow(title: "Recent roughness", value: period.rms, tint: .red)
            ValueRow(title: "Recent peak", value: period.peak, tint: .yellow)
            Text("RMS of vibration \(Self.bandText) in m/s². Recent values cover the last \(Int(period.duration.rounded())) s")
                .font(.caption2)
                .foregroundStyle(.gray)
        }
    }

    private static var bandText: String {
        let b = MotionService.band.sanitized(sampleRate: MotionService.sampleRate)
        return "\(b.low.formatted(.number.precision(.fractionLength(0...1))))–\(b.high.formatted(.number.precision(.fractionLength(0...1)))) Hz"
    }

    private struct ValueRow: View {
        let title: String
        let value: Double?
        let tint: Color

        var body: some View {
            HStack(spacing: 8) {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.gray)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 130, alignment: .leading)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(tint)
                            .frame(width: geo.size.width * min(1, max(0, (value ?? 0) / StatsSection.fullScale)))
                            .animation(.linear(duration: 0.1), value: value)
                    }
                }
                .frame(height: 10)
                Text(value.map { String(format: "%.2f", $0) } ?? "–")
                    .font(.callout.monospacedDigit().bold())
                    .frame(width: 50, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
