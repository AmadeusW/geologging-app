import SwiftUI
import GeoLogCore

/// Microphone display mode: takes the map's place and shows what is being captured.
/// Top: graph of the last `history.duration` seconds. Below: current level, then the "recent"
/// stats of the current `SoundPeriod` (restarts at every GPS track point, at most every `maxStretch` s).
///
/// Service properties that change at the reading rate (current values, `history`, `period`) are only
/// read inside the subviews, so only they re-render per reading.
struct SoundPanel: View {
    let sound: AmbientSoundService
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
        if sound.isDenied { return ("Microphone access denied.\nAllow it in iOS Settings.", "mic.slash") }
        if !AmbientSoundService.isEnabled { return ("Microphone is off in iOS Settings.", "mic.slash") }
        if !isRecording { return ("Start recording to capture sound.", "mic") }
        if !sound.isRunning { return ("Starting microphone…", "mic") }
        return nil
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            GraphSection(sound: sound)
                .frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
            StatsSection(sound: sound)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Reads `history` only.
private struct GraphSection: View {
    let sound: AmbientSoundService

    var body: some View {
        SoundGraph(readings: sound.history.readings, duration: sound.history.duration)
    }
}

/// Reads the current values and `period`.
private struct StatsSection: View {
    let sound: AmbientSoundService

    var body: some View {
        let period = sound.period
        VStack(alignment: .leading, spacing: 6) {
            LevelRow(title: "Current loudness", db: sound.currentLoudness, tint: .orange)
            LevelRow(title: "Recent max loudness", db: period.maxAverage, tint: .red)
            LevelRow(title: "Median loudness", db: period.median, tint: .yellow)
            Divider()
            ClassRow(title: "Sound now", name: sound.soundNow, confidence: sound.soundNowConfidence)
            ClassRow(title: "Recent sound", name: period.topClass, confidence: period.topConfidence)
            Text("Recent and median values cover the time since the last GPS track point (at most \(AmbientSoundService.maxStretch, format: .number.precision(.fractionLength(0))) s)")
                .font(.caption2)
                .foregroundStyle(.gray)
        }
    }
}

/// One line: title left, bar middle, dBFS value right.
private struct LevelRow: View {
    let title: String
    let db: Double?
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
                        .frame(width: geo.size.width * LevelMeter.fraction(db))
                        .animation(.linear(duration: 0.1), value: db)
                }
            }
            .frame(height: 10)
            Text(Self.format(db))
                .font(.callout.monospacedDigit().bold())
                .frame(width: 60, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    static func format(_ db: Double?) -> String {
        guard let db, db > LevelMeter.floorDB else { return "– dB" }
        return String(format: "%.0f dB", db)
    }
}

/// One line: title left, class name, confidence right.
private struct ClassRow: View {
    let title: String
    let name: String?
    let confidence: Double?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.gray)
                .lineLimit(1)
                .frame(width: 130, alignment: .leading)
            Text(name.map(SoundSummary.displayName) ?? "–")
                .font(.callout.bold())
                .lineLimit(1)
            Spacer(minLength: 4)
            if let confidence {
                Text("\(Int((confidence * 100).rounded())) %")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.gray)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
