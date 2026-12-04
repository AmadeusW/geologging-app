import Foundation

/// One sample of the breadcrumb trail. Deliberately small: it is written every few seconds.
public struct TrackPoint: Equatable {
    public var timestamp: Date
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    /// What the microphone heard since the previous point (max / median loudness, best class);
    /// nil = no microphone data.
    public var sound: SoundSummary?

    public init(timestamp: Date, latitude: Double, longitude: Double, horizontalAccuracy: Double,
                sound: SoundSummary? = nil) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.sound = sound
    }
}

/// User-tunable tracking parameters. Persisted as JSON by the app.
public struct TrackSettings: JSONConfig, Equatable {
    /// Minimum seconds between recorded points.
    public var sampleInterval: TimeInterval
    /// Fixes with a worse (larger) accuracy than this, in metres, are not recorded.
    public var maxAccuracy: Double
    /// A silence longer than this (seconds) breaks the drawn line (tunnel, GPS loss, app paused).
    public var maxGap: TimeInterval

    public init(sampleInterval: TimeInterval = 5, maxAccuracy: Double = 50, maxGap: TimeInterval = 120) {
        self.sampleInterval = sampleInterval
        self.maxAccuracy = maxAccuracy
        self.maxGap = maxGap
    }

    public static let `default` = TrackSettings()

    /// Clamps nonsense (zero/negative interval would record every fix).
    public var sanitized: TrackSettings {
        TrackSettings(sampleInterval: max(1, sampleInterval),
                      maxAccuracy: max(1, maxAccuracy),
                      maxGap: max(sampleInterval, maxGap))
    }
}

/// Down-samples the raw fix stream (CoreLocation delivers ~1 Hz) to `settings.sampleInterval`.
/// Time comes from the fix itself, so it is deterministic and testable.
public struct TrackSampler {
    public var settings: TrackSettings
    private var lastAccepted: Date?
    /// Fixes arrive with jitter; without slack a 5 s interval would often become 6 s.
    private let tolerance: TimeInterval = 0.5

    public init(settings: TrackSettings = .default) {
        self.settings = settings.sanitized
    }

    public mutating func offer(_ fix: LocationFix) -> TrackPoint? {
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= settings.maxAccuracy else { return nil }
        if let last = lastAccepted, fix.timestamp.timeIntervalSince(last) < settings.sampleInterval - tolerance {
            return nil
        }
        lastAccepted = fix.timestamp
        return TrackPoint(timestamp: fix.timestamp, latitude: fix.latitude,
                          longitude: fix.longitude, horizontalAccuracy: fix.horizontalAccuracy)
    }
}

/// Append-only text format, one point per line: `unix_seconds,lat,lon,accuracy_m` and the sound
/// since the previous point (`CSV.soundFields`, empty when the mic was off).
/// Appending a line never rewrites the file, so each write is O(1) and a crash loses at most
/// the buffered points. Malformed lines (e.g. a torn last line) are skipped on read; files from
/// before the sound columns (4 fields) still load.
public enum TrackCSV {
    public static let header = "unix_time,latitude,longitude,accuracy_m,max_loudness_db,median_loudness_db,sound,sound_confidence"

    public static func line(_ p: TrackPoint) -> String {
        ([String(format: "%d,%.6f,%.6f,%.0f", Int(p.timestamp.timeIntervalSince1970.rounded()),
                 p.latitude, p.longitude, p.horizontalAccuracy)] + CSV.soundFields(p.sound))
            .joined(separator: ",")
    }

    public static func parse(_ text: String) -> [TrackPoint] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let f = raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4 || f.count == 8, let t = Double(f[0]), let lat = Double(f[1]),
                  let lon = Double(f[2]), let acc = Double(f[3]) else { return nil }
            var sound: SoundSummary?
            if f.count == 8, f[4...].contains(where: { !$0.isEmpty }) {
                sound = SoundSummary(recentMaxLoudness: Double(f[4]), medianLoudness: Double(f[5]),
                                     recentSound: f[6].isEmpty ? nil : f[6],
                                     recentSoundConfidence: Double(f[7]))
            }
            return TrackPoint(timestamp: Date(timeIntervalSince1970: t),
                              latitude: lat, longitude: lon, horizontalAccuracy: acc, sound: sound)
        }
    }
}

public enum Track {
    /// Splits points into continuous runs wherever consecutive points are more than `maxGap`
    /// seconds apart, so the map doesn't draw a straight line across a gap.
    public static func segments(_ points: [TrackPoint], maxGap: TimeInterval) -> [[TrackPoint]] {
        var result: [[TrackPoint]] = []
        var current: [TrackPoint] = []
        for p in points {
            if let last = current.last, p.timestamp.timeIntervalSince(last.timestamp) > maxGap {
                result.append(current)
                current = []
            }
            current.append(p)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Splits one segment into runs of the same loudness band, for colouring. The piece from
    /// point i-1 to point i takes point i's band (the audio heard while walking it). Neighbouring
    /// runs share their joining point, so the line stays continuous.
    public static func loudnessRuns(_ segment: [TrackPoint]) -> [TrackRun] {
        var runs: [TrackRun] = []
        for (previous, point) in zip(segment, segment.dropFirst()) {
            let band = LoudnessBand(maxLoudness: point.sound?.recentMaxLoudness)
            if let last = runs.last, last.band == band {
                runs[runs.count - 1].points.append(point)
            } else {
                runs.append(TrackRun(band: band, points: [previous, point]))
            }
        }
        return runs
    }
}

/// Part of a track drawn in one colour.
public struct TrackRun: Equatable {
    /// nil = no microphone data.
    public var band: LoudnessBand?
    public var points: [TrackPoint]

    public init(band: LoudnessBand?, points: [TrackPoint]) {
        self.band = band
        self.points = points
    }
}

/// Max loudness (dBFS) in colour bands. A boundary value belongs to the louder band.
public enum LoudnessBand: Equatable {
    case quiet          // below -60
    case low            // -60 ..< -50
    case moderate       // -50 ..< -40
    case loud           // -40 ..< -30
    case veryLoud       // -30 and above

    /// nil when there is no reading.
    public init?(maxLoudness db: Double?) {
        guard let db else { return nil }
        switch db {
        case ..<(-60): self = .quiet
        case ..<(-50): self = .low
        case ..<(-40): self = .moderate
        case ..<(-30): self = .loud
        default: self = .veryLoud
        }
    }
}
