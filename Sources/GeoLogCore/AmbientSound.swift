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

    static func decibels(_ amplitude: Double) -> Double {
        guard amplitude > 0 else { return floorDB }
        return max(floorDB, 20 * log10(amplitude))
    }
}

/// What the microphone heard between two log rows.
public struct SoundSummary: Equatable {
    /// Loudest average (RMS) buffer level, dBFS.
    public var averagePower: Double?
    /// Loudest single-sample peak, dBFS.
    public var peakPower: Double?
    /// Most confident `SoundAnalysis` class (e.g. "car_horn") and its confidence 0...1.
    public var soundClass: String?
    public var classConfidence: Double?

    public init(averagePower: Double? = nil, peakPower: Double? = nil,
                soundClass: String? = nil, classConfidence: Double? = nil) {
        self.averagePower = averagePower
        self.peakPower = peakPower
        self.soundClass = soundClass
        self.classConfidence = classConfidence
    }
}

/// Collects the max level and best classification since the last `drain()` (one log row).
public struct SoundAccumulator {
    private var summary = SoundSummary()
    private var hasData = false

    public init() {}

    public mutating func addLevel(average: Double, peak: Double) {
        summary.averagePower = max(summary.averagePower ?? -.infinity, average)
        summary.peakPower = max(summary.peakPower ?? -.infinity, peak)
        hasData = true
    }

    public mutating func addClassification(_ name: String, confidence: Double) {
        if confidence > (summary.classConfidence ?? -.infinity) {
            summary.soundClass = name
            summary.classConfidence = confidence
        }
        hasData = true
    }

    /// Returns what was collected (nil if the microphone delivered nothing) and starts over.
    public mutating func drain() -> SoundSummary? {
        defer { reset() }
        return hasData ? summary : nil
    }

    public mutating func reset() {
        summary = SoundSummary()
        hasData = false
    }
}
