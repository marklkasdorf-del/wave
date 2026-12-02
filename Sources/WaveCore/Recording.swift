import Foundation

/// Landmark-only recording (no video, no images) of what the engine saw, for tuning and for
/// turning real hands into regression tests. One file per Practice target.
public struct LandmarkRecording: Codable, Sendable {
    public struct Frame: Codable, Sendable {
        public var t: Double
        /// nil = no usable hand this tick (the engine still needs the tick).
        public var points: [Double]?          // 42 numbers: x0,y0,x1,y1,... raw Vision coords
        public var confidences: [Float]?
        public var chirality: String?         // "left" / "right" / nil
        public var aspect: Double
        public init(t: Double, points: [Double]?, confidences: [Float]?, chirality: String?, aspect: Double) {
            self.t = t; self.points = points; self.confidences = confidences
            self.chirality = chirality; self.aspect = aspect
        }
    }

    public var version = 1
    public var app: String
    /// The gesture the user was attempting (a `GestureKind` raw value), if known.
    public var gesture: String?
    public var sensitivity: Double?
    public var frames: [Frame]

    public init(app: String, gesture: String?, sensitivity: Double? = nil, frames: [Frame] = []) {
        self.app = app; self.gesture = gesture; self.sensitivity = sensitivity; self.frames = frames
    }

    public static func frame(from f: LandmarkFrame?, time: Double, aspect: Double) -> Frame {
        guard let f else { return Frame(t: time, points: nil, confidences: nil, chirality: nil, aspect: aspect) }
        let side: String? = f.chirality.map { $0 == .left ? "left" : "right" }
        return Frame(t: f.time, points: f.points.flatMap { [$0.x, $0.y] }, confidences: f.confidences,
                     chirality: side, aspect: f.aspect)
    }

    public func landmarkFrames() -> [(time: Double, frame: LandmarkFrame?)] {
        frames.map { fr in
            guard let p = fr.points, p.count == 42 else { return (fr.t, nil) }
            let pts = stride(from: 0, to: 42, by: 2).map { Point2(p[$0], p[$0 + 1]) }
            let ch: Chirality? = fr.chirality == "left" ? .left : (fr.chirality == "right" ? .right : nil)
            return (fr.t, LandmarkFrame(time: fr.t, points: pts, confidences: fr.confidences, aspect: fr.aspect, chirality: ch))
        }
    }

    /// Feed the recording through a fresh engine, exactly as the live tracker would.
    public func replay(config: GestureConfig = GestureConfig()) -> [(t: Double, event: GestureEvent)] {
        var engine = GestureEngine(config: config)
        var out: [(Double, GestureEvent)] = []
        for (t, f) in landmarkFrames() {
            let events = f.map { engine.process($0) } ?? engine.processNoHand(at: t)
            for e in events { out.append((t, e)) }
        }
        return out
    }

    public static func load(_ url: URL) throws -> LandmarkRecording {
        try JSONDecoder().decode(LandmarkRecording.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }
}

/// Thread-safe frame collector used by the live tracker.
public final class FrameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [LandmarkRecording.Frame] = []
    public let gesture: GestureKind?
    private let sensitivity: Double
    /// File-name tag; defaults to the gesture (Teach Wave uses it for custom gestures and "rest").
    private let tag: String?

    public init(gesture: GestureKind?, sensitivity: Double, tag: String? = nil) {
        self.gesture = gesture; self.sensitivity = sensitivity; self.tag = tag
    }

    public func add(_ f: LandmarkRecording.Frame) { lock.lock(); frames.append(f); lock.unlock() }

    public var count: Int { lock.lock(); defer { lock.unlock() }; return frames.count }

    /// Writes `<timestamp>-<gesture>.json` into `directory`. Returns nil if nothing was recorded.
    @discardableResult
    public func save(into directory: URL, version: String) -> URL? {
        lock.lock(); let fs = frames; lock.unlock()
        guard fs.contains(where: { $0.points != nil }) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let name = "\(f.string(from: Date()))-\(tag ?? gesture?.rawValue ?? "any").json"
        let url = directory.appendingPathComponent(name)
        let rec = LandmarkRecording(app: version, gesture: gesture?.rawValue, sensitivity: sensitivity, frames: fs)
        do { try rec.save(to: url); return url } catch { return nil }
    }
}
