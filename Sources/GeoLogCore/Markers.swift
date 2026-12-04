import Foundation

/// A logged entry placed on the map. The emoji comes from `SequenceMap`, shared with the keypad.
public struct LogMarker: Equatable, Identifiable {
    public var id: Int            // index in the entry list: stable, since entries are append-only
    public var label: String
    public var timestamp: Date
    public var latitude: Double
    public var longitude: Double
    public var emoji: String

    /// Shown for automatic "sound changed" rows.
    public static let soundChangedEmoji = "🔊"

    /// Entries without a GPS fix cannot be placed and are skipped. Automatic interval
    /// ("ambient") rows are skipped too: one every ~20 s would bury the map.
    public static func markers(from entries: [LogEntry], map: SequenceMap = .default) -> [LogMarker] {
        entries.enumerated().compactMap { i, e in
            guard let fix = e.fix, let emoji = emoji(for: e, map: map) else { return nil }
            return LogMarker(id: i, label: e.label, timestamp: e.timestamp,
                             latitude: fix.latitude, longitude: fix.longitude, emoji: emoji)
        }
    }

    /// nil = not shown on the map.
    static func emoji(for entry: LogEntry, map: SequenceMap) -> String? {
        if entry.isKeyPress { return map.emoji(for: entry.keys) }
        return entry.label == LogEntry.soundChangedLabel ? soundChangedEmoji : nil
    }
}
