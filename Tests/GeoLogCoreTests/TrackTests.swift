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
        let text = TrackCSV.header + "\n" + TrackCSV.line(p) + "\n" + "1000005,52.12"
        XCTAssertEqual(TrackCSV.parse(text), [p])
    }

    func testCSVRoughnessAndOldFiles() {
        let rough = TrackPoint(timestamp: t0, latitude: 1, longitude: 2, horizontalAccuracy: 4, roughness: 1.2345)
        let line = TrackCSV.line(rough)
        XCTAssertTrue(line.hasSuffix(",4,1.234") || line.hasSuffix(",4,1.235"), line)
        XCTAssertEqual(TrackCSV.parse(line).first?.roughness ?? 0, 1.235, accuracy: 0.002)
        // Written without roughness: empty last field. Old 4-field lines load with nil.
        let plain = TrackPoint(timestamp: t0, latitude: 1, longitude: 2, horizontalAccuracy: 4)
        XCTAssertTrue(TrackCSV.line(plain).hasSuffix(",4,"))
        XCTAssertEqual(TrackCSV.parse(TrackCSV.line(plain)), [plain])
        XCTAssertEqual(TrackCSV.parse("1000000,1.000000,2.000000,4"), [plain])
    }

    func testSegmentsSplitOnGap() {
        let pts = [0, 5, 10, 200, 205].map {
            TrackPoint(timestamp: t0.addingTimeInterval($0), latitude: 0, longitude: 0, horizontalAccuracy: 1)
        }
        XCTAssertEqual(Track.segments(pts, maxGap: 120).map(\.count), [3, 2])
        XCTAssertEqual(Track.segments([], maxGap: 120), [])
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
        let ambient = LogEntry.ambient(timestamp: t0, fix: fix(1), sound: nil)
        XCTAssertEqual(change.label, "sound")
        XCTAssertEqual(ambient.label, "ambient")
        XCTAssertFalse(change.isKeyPress)

        let key = LogEntry(timestamp: t0, label: "flag", keys: [.middleLeft], fix: fix(2))
        let m = LogMarker.markers(from: [change, ambient, key])
        XCTAssertEqual(m.map(\.id), [0, 2])          // interval rows stay off the map
        XCTAssertEqual(m[0].emoji, LogMarker.soundChangedEmoji)
        XCTAssertEqual(m[1].emoji, "🚩")

        let lines = CSV.render([change, ambient]).split(separator: "\n")
        XCTAssertTrue(lines[1].contains(",sound,,"), String(lines[1]))   // empty keys column
        XCTAssertTrue(lines[1].hasSuffix(",-40.0,-55.0,speech,0.80,,,"), String(lines[1]))
        XCTAssertTrue(lines[2].contains(",ambient,,"), String(lines[2]))
        XCTAssertTrue(lines[2].hasSuffix(",,,,,,,"), String(lines[2]))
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
}
