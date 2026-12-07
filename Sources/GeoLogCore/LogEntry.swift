import Foundation

public struct LocationFix: Equatable {
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    public var timestamp: Date

    public init(latitude: Double, longitude: Double, horizontalAccuracy: Double, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
    }
}

public struct LogEntry: Equatable {
    public var timestamp: Date
    public var label: String
    /// Short label written to the CSV; nil means use `label`.
    public var csvLabel: String?
    public var keys: [Key]
    public var fix: LocationFix?
    /// Max sound level / best sound class since the previous entry; nil if the mic was off.
    public var sound: SoundSummary?
    /// Road vibration since the previous entry; nil if the motion sensor was off.
    public var motion: MotionSummary?

    public init(timestamp: Date, label: String, csvLabel: String? = nil, keys: [Key], fix: LocationFix?,
                sound: SoundSummary? = nil, motion: MotionSummary? = nil) {
        self.timestamp = timestamp
        self.label = label
        self.csvLabel = csvLabel
        self.keys = keys
        self.fix = fix
        self.sound = sound
        self.motion = motion
    }
}

public enum CSV {
    public static let header = "timestamp,label,keys,latitude,longitude,accuracy_m,fix_age_s,recent_max_loudness_db,median_loudness_db,recent_sound,recent_sound_confidence,road_rms_ms2,road_mean_abs_ms2,road_peak_ms2"

    public static func render(_ entries: [LogEntry]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = [header]
        for e in entries {
            var fields = [
                iso.string(from: e.timestamp),
                escape(e.csvLabel ?? e.label),
                e.keys.map { String($0.keypadDigit) }.joined(separator: "-"),
            ]
            if let f = e.fix {
                fields += [
                    String(format: "%.6f", f.latitude),
                    String(format: "%.6f", f.longitude),
                    String(format: "%.1f", f.horizontalAccuracy),
                    String(format: "%.1f", max(0, e.timestamp.timeIntervalSince(f.timestamp))),
                ]
            } else {
                fields += ["", "", "", ""]
            }
            let s = e.sound
            fields += [
                s?.recentMaxLoudness.map { String(format: "%.1f", $0) } ?? "",
                s?.medianLoudness.map { String(format: "%.1f", $0) } ?? "",
                s?.recentSound.map(escape) ?? "",
                s?.recentSoundConfidence.map { String(format: "%.2f", $0) } ?? "",
                e.motion.map { String(format: "%.3f", $0.rms) } ?? "",
                e.motion.map { String(format: "%.3f", $0.meanAbs) } ?? "",
                e.motion.map { String(format: "%.3f", $0.peak) } ?? "",
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// Rows the microphone writes on its own (see `SoundAutoLog`). They have no keys, so the CSV
/// `keys` column is empty; the detected class is in the `sound` column.
public extension LogEntry {
    /// Label of a row for a newly detected sound.
    static let soundChangedLabel = "sound"
    /// Label of a row for background sound: nothing logged for the interval, or what was heard
    /// just before a new sound.
    static let ambientLabel = "ambient"

    static func soundChanged(timestamp: Date, fix: LocationFix?, sound: SoundSummary?,
                             motion: MotionSummary? = nil) -> LogEntry {
        LogEntry(timestamp: timestamp, label: soundChangedLabel, keys: [], fix: fix, sound: sound, motion: motion)
    }

    static func ambient(timestamp: Date, fix: LocationFix?, sound: SoundSummary?,
                        motion: MotionSummary? = nil) -> LogEntry {
        LogEntry(timestamp: timestamp, label: ambientLabel, keys: [], fix: fix, sound: sound, motion: motion)
    }

    /// True for rows written by a key sequence (as opposed to the microphone).
    var isKeyPress: Bool { !keys.isEmpty }
}
