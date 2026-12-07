import Foundation

/// Pass band of the road-vibration filter, in Hz. See `road-surface.md` for why 2-40 Hz.
public struct MotionBand: Equatable {
    public var low: Double
    public var high: Double

    public static let `default` = MotionBand(low: 2, high: 40)

    public init(low: Double, high: Double) {
        self.low = low
        self.high = high
    }

    /// Usable edges for `sampleRate`: the top stays below 45 % of the rate (a biquad low-pass
    /// close to Nyquist is meaningless) and `low` below `high`; otherwise the default band.
    public func sanitized(sampleRate: Double) -> MotionBand {
        let ceiling = sampleRate * 0.45
        guard low.isFinite, high.isFinite, low > 0, high > low else {
            return Self.default.clamped(to: ceiling)
        }
        return clamped(to: ceiling)
    }

    private func clamped(to ceiling: Double) -> MotionBand {
        let h = min(high, ceiling)
        return MotionBand(low: min(low, h / 2), high: h)
    }
}

/// Second-order IIR section (RBJ cookbook, Q = 1/sqrt 2, i.e. Butterworth), direct form I.
struct Biquad {
    private let b0, b1, b2, a1, a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    enum Kind { case lowPass, highPass }

    init(_ kind: Kind, cutoff: Double, sampleRate: Double) {
        let w0 = 2 * Double.pi * cutoff / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2 * (1 / 2.0.squareRoot()))
        let a0 = 1 + alpha
        switch kind {
        case .lowPass:
            b0 = (1 - cosW) / 2 / a0
            b1 = (1 - cosW) / a0
            b2 = b0
        case .highPass:
            b0 = (1 + cosW) / 2 / a0
            b1 = -(1 + cosW) / a0
            b2 = b0
        }
        a1 = -2 * cosW / a0
        a2 = (1 - alpha) / a0
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}

/// High-pass at `band.low` followed by low-pass at `band.high` (each 2nd order, 12 dB/octave).
public struct BandPassFilter {
    private var highPass: Biquad
    private var lowPass: Biquad

    public init(band: MotionBand, sampleRate: Double) {
        let b = band.sanitized(sampleRate: sampleRate)
        highPass = Biquad(.highPass, cutoff: b.low, sampleRate: sampleRate)
        lowPass = Biquad(.lowPass, cutoff: b.high, sampleRate: sampleRate)
    }

    public mutating func process(_ x: Double) -> Double { lowPass.process(highPass.process(x)) }
}

/// What `MotionMeter` makes of one accelerometer sample.
public struct MotionOutput: Equatable {
    /// Length of the band-passed acceleration vector, m/s^2. Always >= 0.
    public var magnitude: Double
    /// RMS of `magnitude` over the last `smoothing` seconds, m/s^2 (the graph's "current" value).
    public var smoothedRMS: Double
    /// True about every `outputInterval` seconds: time to add a `MotionReading` to the graph.
    public var readingDue: Bool
}

/// Turns raw user acceleration (gravity already removed, m/s^2, device axes) into the single
/// roughness signal: band-pass each axis, then take the vector length. Filtering per axis first
/// matters: filtering the magnitude would rectify it and smear the spectrum.
/// Samples are assumed evenly spaced at `sampleRate`. The first `warmup` seconds are dropped
/// (the filters start from rest and ring).
public struct MotionMeter {
    public let sampleRate: Double
    private var fx, fy, fz: BandPassFilter
    private var squares: [Double]
    private var next = 0
    private var filled = 0
    private var sum = 0.0
    private var warmupLeft: Int
    private let outputEvery: Int
    private var sinceOutput = 0

    public init(band: MotionBand = .default, sampleRate: Double = 100,
                smoothing: TimeInterval = 0.5, outputInterval: TimeInterval = 0.1,
                warmup: TimeInterval = 1) {
        self.sampleRate = sampleRate
        fx = BandPassFilter(band: band, sampleRate: sampleRate)
        fy = fx
        fz = fx
        squares = Array(repeating: 0, count: max(1, Int((smoothing * sampleRate).rounded())))
        outputEvery = max(1, Int((outputInterval * sampleRate).rounded()))
        warmupLeft = max(0, Int((warmup * sampleRate).rounded()))
    }

    /// nil while warming up.
    public mutating func process(x: Double, y: Double, z: Double) -> MotionOutput? {
        let ax = fx.process(x), ay = fy.process(y), az = fz.process(z)
        guard warmupLeft == 0 else {
            warmupLeft -= 1
            return nil
        }
        let sq = ax * ax + ay * ay + az * az
        sum += sq - squares[next]
        squares[next] = sq
        next = (next + 1) % squares.count
        filled = min(filled + 1, squares.count)
        sinceOutput += 1
        let due = sinceOutput >= outputEvery
        if due { sinceOutput = 0 }
        return MotionOutput(magnitude: sq.squareRoot(),
                            smoothedRMS: (max(0, sum) / Double(filled)).squareRoot(),
                            readingDue: due)
    }
}

/// Roughness of a stretch of road: what is logged. All m/s^2.
public struct MotionSummary: Equatable {
    /// Root mean square of the band-passed acceleration magnitude: the headline number.
    public var rms: Double
    /// Mean of the absolute (magnitude) acceleration: the same signal averaged without
    /// squaring, so less sensitive to single jolts.
    public var meanAbs: Double
    /// Largest magnitude: one pothole barely moves the RMS but shows here.
    public var peak: Double
    public var sampleCount: Int

    public init(rms: Double, meanAbs: Double, peak: Double, sampleCount: Int) {
        self.rms = rms
        self.meanAbs = meanAbs
        self.peak = peak
        self.sampleCount = sampleCount
    }
}

/// Collects magnitudes since the last log row. Normalised by sample count, so rows of any
/// length are comparable. Memory is bounded: samples are folded into 0.25 s buckets, which is
/// also the precision of `drain(before:)` (a bucket holding the cutoff goes to the later part).
/// Times are seconds on any monotonic clock.
public struct MotionAccumulator {
    public static let bucketWidth: TimeInterval = 0.25

    private struct Bucket {
        var index: Int
        var sumSquares = 0.0
        var sumAbs = 0.0
        var peak = 0.0
        var count = 0
    }
    private var buckets: [Bucket] = []

    public init() {}

    public mutating func add(_ magnitude: Double, at time: TimeInterval) {
        let index = Int((time / Self.bucketWidth).rounded(.down))
        if buckets.last?.index != index { buckets.append(Bucket(index: index)) }
        let m = abs(magnitude)
        buckets[buckets.count - 1].sumSquares += m * m
        buckets[buckets.count - 1].sumAbs += m
        buckets[buckets.count - 1].peak = max(buckets[buckets.count - 1].peak, m)
        buckets[buckets.count - 1].count += 1
    }

    /// Everything collected (nil if nothing), without starting over.
    public var current: MotionSummary? { Self.summarize(buckets[...]) }

    /// Everything collected (nil if the sensor delivered nothing); starts over.
    public mutating func drain() -> MotionSummary? {
        defer { reset() }
        return current
    }

    /// What was collected before `cutoff` (nil if nothing); the rest stays for the next row.
    public mutating func drain(before cutoff: TimeInterval) -> MotionSummary? {
        let cutIndex = Int((cutoff / Self.bucketWidth).rounded(.down))
        let n = buckets.firstIndex { $0.index >= cutIndex } ?? buckets.count
        defer { buckets.removeFirst(n) }
        return Self.summarize(buckets[..<n])
    }

    public mutating func reset() { buckets.removeAll() }

    private static func summarize(_ buckets: ArraySlice<Bucket>) -> MotionSummary? {
        let count = buckets.reduce(0) { $0 + $1.count }
        guard count > 0 else { return nil }
        let n = Double(count)
        return MotionSummary(rms: (buckets.reduce(0) { $0 + $1.sumSquares } / n).squareRoot(),
                             meanAbs: buckets.reduce(0) { $0 + $1.sumAbs } / n,
                             peak: buckets.map(\.peak).max() ?? 0,
                             sampleCount: count)
    }
}

/// One point of the live graph (about every 0.1 s). Time is on the same monotonic clock as the
/// accumulator.
public struct MotionReading: Equatable {
    public var time: TimeInterval
    /// RMS over the last ~0.5 s, m/s^2.
    public var rms: Double
    /// RMS of the recent period (`MotionPeriod`) right after this reading.
    public var recentRMS: Double?

    public init(time: TimeInterval, rms: Double, recentRMS: Double? = nil) {
        self.time = time
        self.rms = rms
        self.recentRMS = recentRMS
    }
}

/// Rolling history for the graph: the readings of the last `duration` seconds.
public struct MotionHistory {
    public var duration: TimeInterval
    public private(set) var readings: [MotionReading] = []

    public init(duration: TimeInterval) { self.duration = duration }

    public mutating func add(_ reading: MotionReading) {
        readings.append(reading)
        let cutoff = reading.time - duration
        if let keep = readings.firstIndex(where: { $0.time >= cutoff }) {
            if keep > 0 { readings.removeFirst(keep) }
        } else {
            readings.removeAll()
        }
    }

    public mutating func clear() { readings.removeAll() }
}

/// "Recent" stats shown in the panel: RMS and peak since `start`. Restarts by itself once
/// `duration` has passed (checked when data arrives), or early with `restart(at:)`.
public struct MotionPeriod {
    public var duration: TimeInterval
    public private(set) var start: TimeInterval?
    public private(set) var peak: Double?
    private var sumSquares = 0.0
    private var count = 0

    public init(duration: TimeInterval) { self.duration = duration }

    public var rms: Double? { count > 0 ? (sumSquares / Double(count)).squareRoot() : nil }

    public mutating func add(_ magnitude: Double, at time: TimeInterval) {
        if start == nil || time - start! >= duration { restart(at: time) }
        sumSquares += magnitude * magnitude
        count += 1
        peak = max(peak ?? 0, magnitude)
    }

    /// Empties the stats; the new period begins at `time` (nil = with the next data).
    public mutating func restart(at time: TimeInterval?) {
        start = time
        peak = nil
        sumSquares = 0
        count = 0
    }
}
