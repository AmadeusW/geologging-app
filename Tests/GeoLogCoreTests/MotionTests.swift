import XCTest
@testable import GeoLogCore

final class MotionTests: XCTestCase {
    let fs = 100.0

    /// RMS of the meter's magnitude for a sine of `amplitude` on the z axis at `hz`.
    private func rms(ofSineAt hz: Double, amplitude: Double = 2, seconds: Double = 20,
                     band: MotionBand = .default) -> Double {
        var meter = MotionMeter(band: band, sampleRate: fs)
        var acc = MotionAccumulator()
        for i in 0..<Int(seconds * fs) {
            let t = Double(i) / fs
            if let out = meter.process(x: 0, y: 0, z: amplitude * sin(2 * .pi * hz * t)) {
                acc.add(out.magnitude, at: t)
            }
        }
        return acc.current!.rms
    }

    func testPassBandKeepsAmplitude() {
        // A sine of amplitude A has RMS A/sqrt 2; mid-band is ~unity gain.
        XCTAssertEqual(rms(ofSineAt: 10), 2 / 2.0.squareRoot(), accuracy: 0.05)
    }

    func testPedalingAndSwayAreRejected() {
        XCTAssertLessThan(rms(ofSineAt: 0.5), 0.1 * rms(ofSineAt: 10))
    }

    func testHighFrequencyIsRejected() {
        XCTAssertLessThan(rms(ofSineAt: 48), 0.4 * rms(ofSineAt: 10))
    }

    func testConstantOffsetIsRemoved() {
        // Leftover gravity bleed (a DC offset on one axis) must not count as roughness.
        var meter = MotionMeter(sampleRate: fs)
        var last = 1.0
        for _ in 0..<(10 * Int(fs)) { last = meter.process(x: 0, y: 3, z: 0)?.smoothedRMS ?? last }
        XCTAssertLessThan(last, 0.01)
    }

    func testBandIsConfigurable() {
        let narrow = MotionBand(low: 20, high: 30)
        XCTAssertLessThan(rms(ofSineAt: 5, band: narrow), 0.2 * rms(ofSineAt: 25, band: narrow))
    }

    func testBandSanitizing() {
        XCTAssertEqual(MotionBand(low: 5, high: 2).sanitized(sampleRate: 100), .default)
        XCTAssertEqual(MotionBand(low: -1, high: 40).sanitized(sampleRate: 100), .default)
        XCTAssertEqual(MotionBand(low: 2, high: 400).sanitized(sampleRate: 100).high, 45)
    }

    func testWarmupAndReadingRate() {
        var meter = MotionMeter(sampleRate: fs, outputInterval: 0.1, warmup: 1)
        var outputs: [MotionOutput] = []
        for _ in 0..<300 { if let o = meter.process(x: 1, y: 0, z: 0) { outputs.append(o) } }
        XCTAssertEqual(outputs.count, 200)                       // first second dropped
        XCTAssertEqual(outputs.filter(\.readingDue).count, 20)   // every 0.1 s
    }

    func testAccumulatorStatsAndNormalisation() {
        var a = MotionAccumulator()
        XCTAssertNil(a.current)
        for (i, m) in [3.0, 4.0].enumerated() { a.add(m, at: Double(i) * 0.01) }
        let s = a.drain()!
        XCTAssertEqual(s.rms, (12.5).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(s.meanAbs, 3.5, accuracy: 1e-9)
        XCTAssertEqual(s.peak, 4)
        XCTAssertEqual(s.sampleCount, 2)
        XCTAssertNil(a.drain())

        // Same signal over a longer span gives the same numbers (normalised by count, not time).
        var b = MotionAccumulator()
        for i in 0..<200 { b.add(i.isMultiple(of: 2) ? 3 : 4, at: Double(i) * 0.1) }
        XCTAssertEqual(b.drain()!.rms, s.rms, accuracy: 1e-9)
    }

    func testAccumulatorSplit() {
        var a = MotionAccumulator()
        for i in 0..<100 { a.add(1, at: Double(i) * 0.1) }        // 0...9.9 s
        for i in 100..<200 { a.add(5, at: Double(i) * 0.1) }      // 10...19.9 s
        let before = a.drain(before: 10)!
        XCTAssertEqual(before.rms, 1, accuracy: 1e-9)
        XCTAssertEqual(before.sampleCount, 100)
        let rest = a.drain()!
        XCTAssertEqual(rest.rms, 5, accuracy: 1e-9)
        XCTAssertNil(a.drain(before: 100))
    }

    func testPeriodRollsAndRestarts() {
        var p = MotionPeriod(duration: 10)
        XCTAssertNil(p.rms)
        p.add(3, at: 0)
        p.add(4, at: 5)
        XCTAssertEqual(p.rms!, (12.5).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(p.peak, 4)
        p.add(1, at: 10)                       // period over: starts again with this sample
        XCTAssertEqual(p.rms, 1)
        p.restart(at: nil)
        XCTAssertNil(p.rms)
    }

    func testHistoryKeepsDuration() {
        var h = MotionHistory(duration: 2)
        for i in 0..<50 { h.add(MotionReading(time: Double(i) * 0.1, rms: 1)) }
        XCTAssertEqual(h.readings.first!.time, 2.9, accuracy: 1e-9)
        XCTAssertEqual(h.readings.count, 21)
    }

    func testSettingNumber() {
        XCTAssertEqual(SettingValue.number("2,5", default: 1), 2.5)
        XCTAssertEqual(SettingValue.number("-1", default: 40), 40)
    }
}
