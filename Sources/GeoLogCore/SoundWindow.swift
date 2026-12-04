import Foundation

/// One level-meter reading (one audio buffer, ~85 ms). Times are seconds on any monotonic clock
/// (the app uses `systemUptime`).
public struct SoundReading: Equatable {
    public var time: TimeInterval
    /// RMS level of the buffer ("current loudness"), dBFS.
    public var average: Double
    /// The recent period's median and max level (`SoundPeriod`) right after this reading, so the
    /// graph can draw how they evolved.
    public var median: Double?
    public var max: Double?

    public init(time: TimeInterval, average: Double, median: Double? = nil, max: Double? = nil) {
        self.time = time
        self.average = average
        self.median = median
        self.max = max
    }
}

/// Rolling history for the live graph: the readings of the last `duration` seconds.
public struct SoundHistory {
    public var duration: TimeInterval
    public private(set) var readings: [SoundReading] = []

    public init(duration: TimeInterval) { self.duration = duration }

    public mutating func add(_ reading: SoundReading) {
        readings.append(reading)
        prune(now: reading.time)
    }

    /// Drops readings older than `duration` before `now`.
    public mutating func prune(now: TimeInterval) {
        let cutoff = now - duration
        if let keep = readings.firstIndex(where: { $0.time >= cutoff }) {
            if keep > 0 { readings.removeFirst(keep) }
        } else {
            readings.removeAll()
        }
    }

    public mutating func clear() { readings.removeAll() }
}

/// Stats of the "recent" period shown in the panel: max level, median level and most confident
/// class since `start`. The period restarts by itself once `duration` has passed (checked when
/// data arrives) and can be restarted early with `restart(at:)`.
public struct SoundPeriod {
    public var duration: TimeInterval
    /// When the current period began; nil until the first data arrives.
    public private(set) var start: TimeInterval?
    /// Highest buffer RMS level ("current loudness") in the period, dBFS.
    public private(set) var maxAverage: Double?
    public private(set) var topClass: String?
    public private(set) var topConfidence: Double?
    private var averages: [Double] = []

    public init(duration: TimeInterval) { self.duration = duration }

    /// Median of the buffer RMS levels in the period, dBFS.
    public var median: Double? { SoundSummary.median(averages) }

    public mutating func addLevel(average: Double, at time: TimeInterval) {
        rollIfNeeded(at: time)
        averages.append(average)
        maxAverage = max(maxAverage ?? -.infinity, average)
    }

    public mutating func addClassification(_ name: String, confidence: Double, at time: TimeInterval) {
        rollIfNeeded(at: time)
        if confidence > (topConfidence ?? -.infinity) {
            topClass = name
            topConfidence = confidence
        }
    }

    /// Empties the stats; the new period begins at `time` (nil = with the next data).
    public mutating func restart(at time: TimeInterval?) {
        start = time
        maxAverage = nil
        topClass = nil
        topConfidence = nil
        averages.removeAll()
    }

    private mutating func rollIfNeeded(at time: TimeInterval) {
        if let start, time - start < duration { return }
        restart(at: time)
    }
}

/// Decides when the microphone alone should write log rows:
/// - The classifier reports a class with confidence above `threshold` that differs from the
///   last such class: `.soundChanged(name, at: detected)`. The caller writes two rows: what was
///   heard up to `preRoll` seconds before `detected` (the sound's start usually lands a bit
///   earlier than the classifier notices it), then the new sound since then.
///   If fewer than `minGap` seconds have passed since the previous row (any row), the sound is
///   kept as a candidate and reported by `tick` once the gap is over (or the interval is up);
///   a more confident new sound replaces the candidate.
/// - No row was written for `interval` seconds: `tick` returns `.interval`.
/// Call `rowWritten(at:)` after every row, key-press rows included.
public struct SoundAutoLog {
    public enum Reason: Equatable {
        /// A new sound, first detected at `at` (same clock as the other times).
        case soundChanged(String, at: TimeInterval)
        case interval
    }

    public var threshold: Double
    /// Seconds after any row before a sound change is reported.
    public var minGap: TimeInterval
    public var interval: TimeInterval
    private var lastClass: String?
    private var lastRow: TimeInterval?
    private var candidate: (name: String, confidence: Double, time: TimeInterval)?

    public init(threshold: Double = 0.5, minGap: TimeInterval = 5, interval: TimeInterval = 20) {
        self.threshold = threshold
        self.minGap = minGap
        self.interval = interval
    }

    public mutating func classification(_ name: String, confidence: Double,
                                        at now: TimeInterval) -> Reason? {
        guard confidence > threshold, name != lastClass else { return nil }
        if confidence > (candidate?.confidence ?? -.infinity) {
            // Same sound, more confident: keep when it was first detected.
            candidate = (name, confidence, candidate?.name == name ? candidate!.time : now)
        }
        return fireCandidate(at: now)
    }

    /// A candidate whose gap is over; otherwise `.interval` once `interval` has passed since
    /// the last row (or since the first tick), and on every tick after that until
    /// `rowWritten(at:)` is called.
    public mutating func tick(at now: TimeInterval) -> Reason? {
        if let reason = fireCandidate(at: now) { return reason }
        guard let lastRow else {
            lastRow = now
            return nil
        }
        return now - lastRow >= interval ? .interval : nil
    }

    /// The row used up the audio so far, so a pending candidate is dropped too.
    public mutating func rowWritten(at time: TimeInterval) {
        lastRow = time
        candidate = nil
    }

    /// Forget everything, e.g. when recording pauses.
    public mutating func reset() {
        lastClass = nil
        lastRow = nil
        candidate = nil
    }

    private mutating func fireCandidate(at now: TimeInterval) -> Reason? {
        guard let c = candidate else { return nil }
        if let lastRow, now - lastRow < minGap, now - lastRow < interval { return nil }
        candidate = nil
        lastClass = c.name
        return .soundChanged(c.name, at: c.time)
    }
}
