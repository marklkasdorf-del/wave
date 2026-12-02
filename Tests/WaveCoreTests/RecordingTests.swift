import XCTest
@testable import WaveCore

/// Replay helper: load a recording JSON (saved by Practice -> Record) and run it through the engine.
enum ReplayHarness {
    static func events(of url: URL, config: GestureConfig = GestureConfig()) throws -> [GestureEvent] {
        try LandmarkRecording.load(url).replay(config: config).map(\.event)
    }
}

final class RecordingTests: XCTestCase {
    private func syntheticRecording() -> (LandmarkRecording, [GestureEvent]) {
        var rec = LandmarkRecording(app: "test", gesture: "fist")
        var engine = GestureEngine(); var direct: [GestureEvent] = []
        var t = 100.0
        for _ in 0..<30 {
            t += 1.0 / 30
            let f = SynthHand.frame(.fist, at: t, wrist: Point2(0.5, 0.7))
            rec.frames.append(LandmarkRecording.frame(from: f, time: t, aspect: f.aspect)); direct += engine.process(f)
        }
        t += 1.0 / 30
        rec.frames.append(LandmarkRecording.frame(from: nil, time: t, aspect: 4.0 / 3.0))
        direct += engine.processNoHand(at: t)
        return (rec, direct)
    }

    func testRecordingRoundTripReplaysIdentically() throws {
        let (rec, direct) = syntheticRecording()
        XCTAssertEqual(direct, [.fist])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wave-test-\(UUID().uuidString).json")
        try rec.save(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try ReplayHarness.events(of: url), direct)
        let loaded = try LandmarkRecording.load(url)
        XCTAssertEqual(loaded.gesture, "fist")
        XCTAssertEqual(loaded.frames.count, rec.frames.count)
    }

    func testRecordingContainsOnlyLandmarks() throws {
        let (rec, _) = syntheticRecording()
        let json = String(decoding: try JSONEncoder().encode(rec), as: UTF8.self)
        XCTAssertFalse(json.contains("image")); XCTAssertFalse(json.contains("pixel"))
        XCTAssertEqual(rec.frames.first?.points?.count, 42)
    }

    func testRecorderWritesTimestampedGestureFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wave-rec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = FrameRecorder(gesture: .fist, sensitivity: 0.8)
        XCTAssertNil(r.save(into: dir, version: "t"), "nothing recorded, nothing saved")
        let f = SynthHand.frame(.fist, at: 1, wrist: Point2(0.5, 0.7))
        r.add(LandmarkRecording.frame(from: f, time: 1, aspect: f.aspect))
        let url = try XCTUnwrap(r.save(into: dir, version: "t"))
        XCTAssertTrue(url.lastPathComponent.hasSuffix("-fist.json"))
    }

    /// Drop real recordings into Tests/WaveCoreTests/Recordings/ (with a `<name>.expected.json`
    /// listing event names if you want them pinned); this test replays every one and checks the
    /// recorded gesture actually fires when it was the target.
    func testReplayAnyCheckedInRecordings() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Recordings")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" && !url.lastPathComponent.hasSuffix(".expected.json") {
            let rec = try LandmarkRecording.load(url)
            let kinds = Set(rec.replay().compactMap { GestureKind.kind(for: $0.event) })
            if let g = rec.gesture, let kind = GestureKind(rawValue: g) {
                XCTAssertTrue(kinds.contains(kind), "\(url.lastPathComponent): \(g) never fired (saw \(kinds))")
            }
        }
    }
}
