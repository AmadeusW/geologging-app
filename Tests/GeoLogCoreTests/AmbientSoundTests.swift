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
        a.addLevel(average: -40, peak: -20)
        a.addLevel(average: -30, peak: -25)
        a.addClassification("speech", confidence: 0.6)
        a.addClassification("siren", confidence: 0.9)
        a.addClassification("music", confidence: 0.7)
        XCTAssertEqual(a.drain(), SoundSummary(averagePower: -30, peakPower: -20,
                                               soundClass: "siren", classConfidence: 0.9))
        XCTAssertNil(a.drain())
    }
}
