import Foundation

/// Level of one audio buffer in dBFS (0 = full scale, `floorDB` = silence). Same meaning as
/// `AVAudioRecorder.averagePower` / `peakPower`, but computed from raw samples so a single
/// microphone stream can feed both the meter and sound classification.
public enum LevelMeter {
    public static let floorDB = -160.0

    /// `average` is the RMS level, `peak` the largest absolute sample.
    public static func measure(_ samples: UnsafeBufferPointer<Float>) -> (average: Double, peak: Double) {
        guard !samples.isEmpty else { return (floorDB, floorDB) }
        var sumSquares = 0.0
        var peak = 0.0
        for s in samples {
            let v = Double(abs(s))
            sumSquares += v * v
            if v > peak { peak = v }
        }
        let rms = (sumSquares / Double(samples.count)).squareRoot()
        return (decibels(rms), decibels(peak))
    }

    /// Position of `db` on a meter whose left edge is `minDB` and right edge 0 dBFS, clamped
    /// to 0...1. nil (no reading) is 0.
    public static func fraction(_ db: Double?, minDB: Double = -80) -> Double {
        guard let db, minDB < 0 else { return 0 }
        return min(1, max(0, (db - minDB) / -minDB))
    }

    static func decibels(_ amplitude: Double) -> Double {
        guard amplitude > 0 else { return floorDB }
        return max(floorDB, 20 * log10(amplitude))
    }
}

/// What the microphone heard between two log rows. Same measures as the panel's rows, over
/// the row's span instead of the panel's window. Loudness = buffer RMS level ("current
/// loudness"), dBFS.
public struct SoundSummary: Equatable {
    public var recentMaxLoudness: Double?
    public var medianLoudness: Double?
    /// Most confident `SoundAnalysis` class (e.g. "car_horn") and its confidence 0...1.
    public var recentSound: String?
    public var recentSoundConfidence: Double?

    public init(recentMaxLoudness: Double? = nil, medianLoudness: Double? = nil,
                recentSound: String? = nil, recentSoundConfidence: Double? = nil) {
        self.recentMaxLoudness = recentMaxLoudness
        self.medianLoudness = medianLoudness
        self.recentSound = recentSound
        self.recentSoundConfidence = recentSoundConfidence
    }

    /// Median of `values` (mean of the middle two for an even count); nil if empty.
    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// `SoundAnalysis` identifier made readable: "car_horn" -> "Car horn".
    public static func displayName(_ identifier: String) -> String {
        let words = identifier.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// Collects levels and classifications since the last log row, with their times, so the
/// period can be split: `drain(before:)` takes what came before a moment (e.g. a row for what
/// was heard before a new sound started) and keeps the rest for the next row.
/// Times are seconds on any monotonic clock.
public struct SoundAccumulator {
    private var levels: [(time: TimeInterval, loudness: Double)] = []
    private var classes: [(time: TimeInterval, name: String, confidence: Double)] = []

    public init() {}

    public mutating func addLevel(_ loudness: Double, at time: TimeInterval) {
        levels.append((time, loudness))
    }

    public mutating func addClassification(_ name: String, confidence: Double, at time: TimeInterval) {
        classes.append((time, name, confidence))
    }

    /// Max / median loudness and best class of everything collected (nil if nothing), without starting over.
    public var current: SoundSummary? { Self.summarize(levels[...], classes[...]) }

    /// Returns everything collected (nil if the microphone delivered nothing) and starts over.
    public mutating func drain() -> SoundSummary? {
        defer { reset() }
        return current
    }

    /// Returns what was collected before `cutoff` (nil if nothing) and keeps the rest.
    public mutating func drain(before cutoff: TimeInterval) -> SoundSummary? {
        let l = levels.partition(by: { $0.time >= cutoff })
        let c = classes.partition(by: { $0.time >= cutoff })
        defer {
            levels.removeFirst(l)
            classes.removeFirst(c)
        }
        return Self.summarize(levels[..<l], classes[..<c])
    }

    /// Discards what was collected before `cutoff` (no summary computed).
    public mutating func trim(before cutoff: TimeInterval) {
        levels.removeFirst(levels.partition(by: { $0.time >= cutoff }))
        classes.removeFirst(classes.partition(by: { $0.time >= cutoff }))
    }

    public mutating func reset() {
        levels.removeAll()
        classes.removeAll()
    }

    private static func summarize(_ levels: ArraySlice<(time: TimeInterval, loudness: Double)>,
                                  _ classes: ArraySlice<(time: TimeInterval, name: String, confidence: Double)>)
        -> SoundSummary? {
        guard !levels.isEmpty || !classes.isEmpty else { return nil }
        let best = classes.max { $0.confidence < $1.confidence }
        let loudness = levels.map(\.loudness)
        return SoundSummary(recentMaxLoudness: loudness.max(), medianLoudness: SoundSummary.median(loudness),
                            recentSound: best?.name, recentSoundConfidence: best?.confidence)
    }
}

private extension Array {
    /// Index of the first element matching `isAfter`; elements arrive in time order, so this
    /// splits "before" from "after".
    func partition(by isAfter: (Element) -> Bool) -> Int { firstIndex(where: isAfter) ?? count }
}
