import SwiftUI
import GeoLogCore

/// Microphone display mode: takes the map's place and shows what is being captured.
/// Each meter shows the live level (bar) and the max since the last log row (tick + number on
/// the right), which is the value the next row will record.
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
        VStack(alignment: .leading, spacing: 20) {
            LevelRow(title: "Average loudness", live: sound.live.averagePower,
                     max: sound.pending?.averagePower, tint: .orange)
            LevelRow(title: "Max loudness", live: sound.live.peakPower,
                     max: sound.pending?.peakPower, tint: .red)
            Divider()
            ClassRow(title: "Sound now", name: sound.live.soundClass,
                     confidence: sound.live.classConfidence)
            ClassRow(title: "Best since last entry", name: sound.pending?.soundClass,
                     confidence: sound.pending?.classConfidence)
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Title, live dBFS value, bar with a tick at the max since the last row.
private struct LevelRow: View {
    let title: String
    let live: Double?
    let max: Double?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline).foregroundStyle(.gray)
                Spacer()
                Text(Self.format(live)).font(.title2.monospacedDigit().bold())
                Text("max \(Self.format(max))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.gray)
            }
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(tint)
                        .frame(width: width * LevelMeter.fraction(live))
                        .animation(.linear(duration: 0.1), value: live)
                    if max != nil {
                        Rectangle().fill(.white)
                            .frame(width: 2)
                            .offset(x: Swift.max(0, width * LevelMeter.fraction(max) - 1))
                    }
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .combine)
    }

    static func format(_ db: Double?) -> String {
        guard let db, db > LevelMeter.floorDB else { return "– dB" }
        return String(format: "%.0f dB", db)
    }
}

/// Sound class name and confidence.
private struct ClassRow: View {
    let title: String
    let name: String?
    let confidence: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.gray)
            HStack(alignment: .firstTextBaseline) {
                Text(name.map(SoundSummary.displayName) ?? "–")
                    .font(.title3.bold())
                    .lineLimit(1)
                Spacer()
                if let confidence {
                    Text("\(Int((confidence * 100).rounded())) %")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.gray)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
