import XCTest
@testable import GeoLogCore

final class TrackTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func fix(_ dt: TimeInterval, acc: Double = 5) -> LocationFix {
        LocationFix(latitude: 52.0, longitude: 13.0, horizontalAccuracy: acc, timestamp: t0.addingTimeInterval(dt))
    }

    func testSamplerThinsOneHertzStream() {
        var s = TrackSampler(settings: TrackSettings(sampleInterval: 5))
        let accepted = (0...12).compactMap { s.offer(fix(Double($0))) }
        XCTAssertEqual(accepted.map { $0.timestamp.timeIntervalSince(t0) }, [0, 5, 10])
    }

    func testSamplerToleratesJitter() {
        var s = TrackSampler(settings: TrackSettings(sampleInterval: 5))
        XCTAssertNotNil(s.offer(fix(0)))
        XCTAssertNotNil(s.offer(fix(4.8)))
    }

    func testSamplerRejectsPoorAndInvalidAccuracy() {
        var s = TrackSampler(settings: TrackSettings(maxAccuracy: 30))
        XCTAssertNil(s.offer(fix(0, acc: 31)))
        XCTAssertNil(s.offer(fix(0, acc: -1)))
        XCTAssertNotNil(s.offer(fix(0, acc: 30)))
    }

    func testSettingsSanitizeAndJSONRoundTrip() throws {
        XCTAssertEqual(TrackSettings(sampleInterval: 0).sanitized.sampleInterval, 1)
        let s = TrackSettings(sampleInterval: 10, maxAccuracy: 20, maxGap: 60)
        XCTAssertEqual(TrackSettings.from(jsonData: try s.jsonData()), s)
        XCTAssertEqual(TrackSettings.from(jsonData: Data("junk".utf8)), .default)
    }

    func testCSVRoundTripSkipsTornLine() {
        let p = TrackPoint(timestamp: t0, latitude: 52.123456, longitude: 13.654321, horizontalAccuracy: 4)
        var q = p
        q.timestamp = t0.addingTimeInterval(5)
        q.sound = SoundSummary(recentMaxLoudness: -42.5, medianLoudness: -60.1,
                               recentSound: "speech", recentSoundConfidence: 0.75)
        let text = TrackCSV.header + "\n" + TrackCSV.line(p) + "\n" + TrackCSV.line(q) + "\n" + "1000005,52.12"
        XCTAssertEqual(TrackCSV.parse(text), [p, q])
        XCTAssertTrue(TrackCSV.line(p).hasSuffix(",4,,,,"), TrackCSV.line(p))
        // Files from before the sound columns.
        XCTAssertEqual(TrackCSV.parse("1000000,52.123456,13.654321,4"), [p])
    }

    func testSegmentsSplitOnGap() {
        let pts = [0, 5, 10, 200, 205].map {
            TrackPoint(timestamp: t0.addingTimeInterval($0), latitude: 0, longitude: 0, horizontalAccuracy: 1)
        }
        XCTAssertEqual(Track.segments(pts, maxGap: 120).map(\.count), [3, 2])
        XCTAssertEqual(Track.segments([], maxGap: 120), [])
    }

    func testLoudnessBandBoundaries() {
        XCTAssertNil(LoudnessBand(maxLoudness: nil))
        XCTAssertEqual(LoudnessBand(maxLoudness: -60.1), .quiet)
        XCTAssertEqual(LoudnessBand(maxLoudness: -60), .low)
        XCTAssertEqual(LoudnessBand(maxLoudness: -50), .moderate)
        XCTAssertEqual(LoudnessBand(maxLoudness: -40), .loud)
        XCTAssertEqual(LoudnessBand(maxLoudness: -30), .veryLoud)
        XCTAssertEqual(LoudnessBand(maxLoudness: 0), .veryLoud)
    }

    func testLoudnessRunsColourEachPieceByItsEndPoint() {
        let pts = [nil, -70, -65, -35, nil].enumerated().map { i, db in
            TrackPoint(timestamp: t0.addingTimeInterval(Double(i) * 5), latitude: Double(i), longitude: 0,
                       horizontalAccuracy: 1, sound: db.map { SoundSummary(recentMaxLoudness: $0) })
        }
        let runs = Track.loudnessRuns(pts)
        XCTAssertEqual(runs.map(\.band), [.quiet, .loud, nil])
        // Runs share their joining point.
        XCTAssertEqual(runs.map { $0.points.map(\.latitude) }, [[0, 1, 2], [2, 3], [3, 4]])
        XCTAssertEqual(Track.loudnessRuns(Array(pts.prefix(1))), [])
    }

    func testMarkersSkipEntriesWithoutFixAndUseEmoji() {
        let e1 = LogEntry(timestamp: t0, label: "bus", keys: [.topRight, .topMiddle], fix: fix(0))
        let e2 = LogEntry(timestamp: t0, label: "flag", keys: [.middleLeft], fix: nil)
        let e3 = LogEntry(timestamp: t0, label: "unknown", keys: [.bottomMiddle], fix: fix(1))
        let m = LogMarker.markers(from: [e1, e2, e3])
        XCTAssertEqual(m.map(\.id), [0, 2])
        XCTAssertEqual(m[0].emoji, "🚌")
        XCTAssertEqual(m[1].emoji, SequenceMap.fallbackEmoji)
    }

    func testAutomaticRows() {
        let s = SoundSummary(recentMaxLoudness: -40, medianLoudness: -55, recentSound: "speech", recentSoundConfidence: 0.8)
        let change = LogEntry.soundChanged(timestamp: t0, fix: fix(0), sound: s)
        XCTAssertEqual(change.label, "sound")
        XCTAssertFalse(change.isKeyPress)

        let key = LogEntry(timestamp: t0, label: "flag", keys: [.middleLeft], fix: fix(2))
        let m = LogMarker.markers(from: [change, key])
        XCTAssertEqual(m.map(\.id), [0, 1])
        XCTAssertEqual(m[0].emoji, LogMarker.soundChangedEmoji)
        XCTAssertEqual(m[1].emoji, "🚩")

        let lines = CSV.render([change]).split(separator: "\n")
        XCTAssertTrue(lines[1].contains(",sound,,"), String(lines[1]))   // empty keys column
        XCTAssertTrue(lines[1].hasSuffix(",-40.0,-55.0,speech,0.80"), String(lines[1]))
    }

    func testEveryDefaultEntryHasAnEmoji() {
        for keys in SequenceMap.default.entries.keys {
            XCTAssertNotNil(SequenceMap.default.emojis[keys], "\(keys)")
        }
        XCTAssertEqual(SequenceMap.default.emoji(for: [.middleRight, .middleRight]), "🛻")
        XCTAssertEqual(SequenceMap.default.emoji(for: [.middleRight, .bottomMiddle]), "🏎️")
    }

    func testSharedLabelsCanHaveDifferentEmoji() {
        let map = SequenceMap([[.topLeft]: "idling", [.topRight]: "idling"],
                              emojis: [[.topLeft]: "💨", [.topRight]: "🚬"])
        let e = LogEntry(timestamp: t0, label: "idling", keys: [.topRight], fix: fix(0))
        XCTAssertEqual(LogMarker.markers(from: [e], map: map)[0].emoji, "🚬")
    }

    func testTrackCSVRoundTripsQuotedSound() {
        let sound = SoundSummary(recentMaxLoudness: -30, medianLoudness: -40,
                                 recentSound: "Dog, \"barking\"", recentSoundConfidence: 0.9)
        let p = TrackPoint(timestamp: t0, latitude: 1, longitude: 2, horizontalAccuracy: 3, sound: sound)
        XCTAssertEqual(TrackCSV.parse(TrackCSV.line(p)), [p])
    }

    func testAccumulatorTrimDropsOldAudio() {
        var a = SoundAccumulator()
        a.addLevel(-20, at: 1)
        a.addLevel(-50, at: 10)
        a.trim(before: 5)
        XCTAssertEqual(a.current?.recentMaxLoudness, -50)
    }
}
