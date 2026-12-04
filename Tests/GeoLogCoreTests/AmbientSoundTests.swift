import XCTest
@testable import GeoLogCore

final class AmbientSoundTests: XCTestCase {
    private func measure(_ samples: [Float]) -> (average: Double, peak: Double) {
        samples.withUnsafeBufferPointer { LevelMeter.measure($0) }
    }

    func testFullScaleSquareWaveIsZeroDB() {
        let m = measure([1, -1, 1, -1])
        XCTAssertEqual(m.average, 0, accuracy: 1e-9)
        XCTAssertEqual(m.peak, 0, accuracy: 1e-9)
    }

    func testHalfAmplitudeIsAboutMinusSix() {
        let m = measure([0.5, -0.5, 0.5, -0.5])
        XCTAssertEqual(m.average, -6.02, accuracy: 0.01)
    }

    func testPeakExceedsAverage() {
        let m = measure([0, 0, 0, 1])
        XCTAssertEqual(m.peak, 0, accuracy: 1e-9)
        XCTAssertEqual(m.average, -6.02, accuracy: 0.01)
    }

    func testSilenceAndEmptyHitFloor() {
        XCTAssertEqual(measure([0, 0]).average, LevelMeter.floorDB)
        XCTAssertEqual(measure([]).peak, LevelMeter.floorDB)
    }

    func testAccumulatorKeepsMaxAndResetsOnDrain() {
        var a = SoundAccumulator()
        XCTAssertNil(a.drain())
        a.addLevel(-40, at: 0)
        a.addLevel(-30, at: 1)
        a.addClassification("speech", confidence: 0.6, at: 0)
        a.addClassification("siren", confidence: 0.9, at: 1)
        a.addClassification("music", confidence: 0.7, at: 2)
        XCTAssertEqual(a.drain(), SoundSummary(recentMaxLoudness: -30, medianLoudness: -35,
                                               recentSound: "siren", recentSoundConfidence: 0.9))
        XCTAssertNil(a.drain())
    }

    func testCurrentPeeksWithoutResetting() {
        var a = SoundAccumulator()
        XCTAssertNil(a.current)
        a.addLevel(-40, at: 0)
        XCTAssertEqual(a.current, SoundSummary(recentMaxLoudness: -40, medianLoudness: -40))
        XCTAssertEqual(a.drain(), SoundSummary(recentMaxLoudness: -40, medianLoudness: -40))
        XCTAssertNil(a.current)
    }

    func testDrainBeforeSplitsAtCutoff() {
        var a = SoundAccumulator()
        a.addLevel(-60, at: 0)
        a.addClassification("wind", confidence: 0.7, at: 1)
        a.addLevel(-30, at: 8.5)          // the siren starts
        a.addClassification("siren", confidence: 0.9, at: 10)  // ...and is recognised
        XCTAssertEqual(a.drain(before: 8), SoundSummary(recentMaxLoudness: -60, medianLoudness: -60,
                                                        recentSound: "wind", recentSoundConfidence: 0.7))
        XCTAssertEqual(a.drain(), SoundSummary(recentMaxLoudness: -30, medianLoudness: -30,
                                               recentSound: "siren", recentSoundConfidence: 0.9))
        XCTAssertNil(a.drain(before: 100))
    }

    func testSettingValue() {
        XCTAssertEqual(SettingValue.seconds(nil, default: 5), 5)
        XCTAssertEqual(SettingValue.seconds("300", default: 5), 300)
        XCTAssertEqual(SettingValue.seconds(" 2,5 ", default: 5), 2.5)
        XCTAssertEqual(SettingValue.seconds(NSNumber(value: 45), default: 5), 45)
        XCTAssertEqual(SettingValue.seconds("abc", default: 5), 5)
        XCTAssertEqual(SettingValue.seconds("-1", default: 5), 5)
        XCTAssertEqual(SettingValue.seconds("0", default: 5), 5)
        XCTAssertEqual(SettingValue.seconds("0", default: 5, allowZero: true), 0)
    }

    func testAccumulatorMedian() {
        var a = SoundAccumulator()
        for (i, db) in [-70.0, -40, -60, -50, -65].enumerated() { a.addLevel(db, at: Double(i)) }
        XCTAssertEqual(a.drain()?.medianLoudness, -60)
        XCTAssertNil(SoundSummary.median([]))
        XCTAssertEqual(SoundSummary.median([-10, -20]), -15)
    }

    func testMeterFraction() {
        XCTAssertEqual(LevelMeter.fraction(nil), 0)
        XCTAssertEqual(LevelMeter.fraction(-160), 0)
        XCTAssertEqual(LevelMeter.fraction(-40), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LevelMeter.fraction(0), 1)
        XCTAssertEqual(LevelMeter.fraction(3), 1)
    }

    func testDisplayName() {
        XCTAssertEqual(SoundSummary.displayName("car_horn"), "Car horn")
        XCTAssertEqual(SoundSummary.displayName("speech"), "Speech")
        XCTAssertEqual(SoundSummary.displayName(""), "")
    }
}
