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
    /// Max / median sound level and best sound class: key rows since the last GPS track point,
    /// "sound" rows for the detected sound. nil if the mic was off.
    public var sound: SoundSummary?

    public init(timestamp: Date, label: String, csvLabel: String? = nil, keys: [Key], fix: LocationFix?,
                sound: SoundSummary? = nil) {
        self.timestamp = timestamp
        self.label = label
        self.csvLabel = csvLabel
        self.keys = keys
        self.fix = fix
        self.sound = sound
    }
}

public enum CSV {
    public static let header = "timestamp,label,keys,latitude,longitude,accuracy_m,fix_age_s,recent_max_loudness_db,median_loudness_db,recent_sound,recent_sound_confidence"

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
            fields += soundFields(e.sound)
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// max loudness, median loudness, sound, confidence; empty strings when nil.
    public static func soundFields(_ s: SoundSummary?) -> [String] {
        [
            s?.recentMaxLoudness.map { String(format: "%.1f", $0) } ?? "",
            s?.medianLoudness.map { String(format: "%.1f", $0) } ?? "",
            s?.recentSound.map(escape) ?? "",
            s?.recentSoundConfidence.map { String(format: "%.2f", $0) } ?? "",
        ]
    }

    /// Splits one CSV line into fields, undoing `escape` (quoted fields, doubled quotes).
    public static func parseFields<S: StringProtocol>(_ line: S) -> [String] {
        var fields: [String] = [], field = "", quoted = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            if quoted {
                if c != "\"" { field.append(c) }
                else if i < chars.count, chars[i] == "\"" { field.append(c); i += 1 }
                else { quoted = false }
            } else if c == "\"" { quoted = true }
            else if c == "," { fields.append(field); field = "" }
            else { field.append(c) }
        }
        fields.append(field)
        return fields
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

    static func soundChanged(timestamp: Date, fix: LocationFix?, sound: SoundSummary?) -> LogEntry {
        LogEntry(timestamp: timestamp, label: soundChangedLabel, keys: [], fix: fix, sound: sound)
    }

    /// True for rows written by a key sequence (as opposed to the microphone).
    var isKeyPress: Bool { !keys.isEmpty }
}
