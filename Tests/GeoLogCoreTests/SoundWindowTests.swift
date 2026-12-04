import XCTest
@testable import GeoLogCore

final class SoundWindowTests: XCTestCase {
    func testHistoryKeepsOnlyDuration() {
        var h = SoundHistory(duration: 10)
        for t in stride(from: 0.0, through: 15, by: 1) {
            h.add(SoundReading(time: t, average: -50))
        }
        XCTAssertEqual(h.readings.map(\.time), Array(stride(from: 5.0, through: 15, by: 1)))
        h.prune(now: 100)
        XCTAssertTrue(h.readings.isEmpty)
    }

    func testPeriodMedianMaxAndTopClass() {
        var p = SoundPeriod(duration: 10)
        XCTAssertNil(p.median)
        p.addLevel(average: -60, at: 0)
        p.addLevel(average: -40, at: 1)
        p.addLevel(average: -70, at: 2)
        XCTAssertEqual(p.median, -60)
        p.addLevel(average: -50, at: 3)
        XCTAssertEqual(p.median, -55)        // even count: mean of the middle two
        XCTAssertEqual(p.maxAverage, -40)
        p.addClassification("speech", confidence: 0.6, at: 3)
        p.addClassification("music", confidence: 0.4, at: 4)
        XCTAssertEqual(p.topClass, "speech")
        XCTAssertEqual(p.start, 0)
    }

    func testPeriodRollsOverAfterDuration() {
        var p = SoundPeriod(duration: 10)
        p.addLevel(average: -40, at: 0)
        p.addClassification("siren", confidence: 0.9, at: 5)
        p.addLevel(average: -70, at: 10)
        XCTAssertEqual(p.start, 10)
        XCTAssertEqual(p.maxAverage, -70)
        XCTAssertEqual(p.median, -70)
        XCTAssertNil(p.topClass)
    }

    func testPeriodRestartEarly() {
        var p = SoundPeriod(duration: 10)
        p.addLevel(average: -40, at: 0)
        p.restart(at: 3)
        XCTAssertNil(p.maxAverage)
        p.addLevel(average: -60, at: 12)   // 9 s after the restart: same period
        XCTAssertEqual(p.start, 3)
        XCTAssertEqual(p.maxAverage, -60)
    }

    func testAutoLogOnConfidentNewClassOnly() {
        var a = SoundAutoLog(threshold: 0.5, minGap: 0)
        XCTAssertNil(a.classification("speech", confidence: 0.4, at: 1))
        XCTAssertEqual(a.classification("speech", confidence: 0.7, at: 2), .soundChanged("speech", at: 2))
        XCTAssertNil(a.classification("speech", confidence: 0.9, at: 3))
        XCTAssertNil(a.classification("music", confidence: 0.3, at: 4))   // not confident: no change
        XCTAssertNil(a.classification("speech", confidence: 0.8, at: 5))
        XCTAssertEqual(a.classification("car_horn", confidence: 0.6, at: 6), .soundChanged("car_horn", at: 6))
        a.reset()
        XCTAssertEqual(a.classification("car_horn", confidence: 0.6, at: 7), .soundChanged("car_horn", at: 7))
    }

    func testAutoLogDefersInsideMinGapAndKeepsMostConfident() {
        var a = SoundAutoLog(minGap: 5, interval: 20)
        a.rowWritten(at: 100)                                              // e.g. a key row
        XCTAssertNil(a.classification("dog", confidence: 0.6, at: 101))     // too soon: candidate
        XCTAssertNil(a.classification("siren", confidence: 0.9, at: 102))   // more confident: replaces
        XCTAssertNil(a.classification("speech", confidence: 0.7, at: 103))  // less confident: ignored
        XCTAssertNil(a.tick(at: 104.9))
        XCTAssertEqual(a.tick(at: 105), .soundChanged("siren", at: 102))    // reported at the 5 s mark
        a.rowWritten(at: 105)
        XCTAssertNil(a.tick(at: 106))
        XCTAssertNil(a.classification("siren", confidence: 0.95, at: 111))  // same class: not new
    }

    func testAutoLogKeepsFirstDetectionTimeWhenSameSoundGetsMoreConfident() {
        var a = SoundAutoLog(minGap: 5, interval: 20)
        a.rowWritten(at: 100)
        XCTAssertNil(a.classification("dog", confidence: 0.6, at: 101))
        XCTAssertNil(a.classification("dog", confidence: 0.9, at: 104))
        XCTAssertEqual(a.tick(at: 105), .soundChanged("dog", at: 101))
    }

    func testAutoLogRowDropsPendingCandidate() {
        var a = SoundAutoLog(minGap: 5, interval: 20)
        a.rowWritten(at: 100)
        XCTAssertNil(a.classification("dog", confidence: 0.6, at: 101))
        a.rowWritten(at: 103)                                              // key row used up the dog
        XCTAssertNil(a.tick(at: 108))
    }

    func testAutoLogImmediateWhenGapIsOver() {
        var a = SoundAutoLog(minGap: 5)
        a.rowWritten(at: 100)
        XCTAssertEqual(a.classification("dog", confidence: 0.9, at: 105), .soundChanged("dog", at: 105))
    }

    func testAutoLogGapLongerThanIntervalFiresAtInterval() {
        var a = SoundAutoLog(minGap: 300, interval: 20)
        a.rowWritten(at: 100)
        XCTAssertNil(a.classification("dog", confidence: 0.9, at: 110))
        XCTAssertEqual(a.tick(at: 120), .soundChanged("dog", at: 110))      // instead of a plain interval row
    }

    func testAutoLogInterval() {
        var a = SoundAutoLog(interval: 20)
        XCTAssertNil(a.tick(at: 100))       // first tick starts the clock
        XCTAssertNil(a.tick(at: 119))
        XCTAssertEqual(a.tick(at: 120), .interval)
        XCTAssertEqual(a.tick(at: 121), .interval)
        a.rowWritten(at: 121)
        XCTAssertNil(a.tick(at: 140))
        XCTAssertEqual(a.tick(at: 141), .interval)
    }
}
