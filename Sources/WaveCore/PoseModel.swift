import Foundation

/// Wave's personal pose model: a tiny k-nearest-neighbours classifier over the user's own taught
/// hand shapes. PURE Swift (no frameworks), so it is unit-tested like the rest of WaveCore.
///
/// Classes are labels: a `GestureKind.rawValue` for built-in and custom gestures, plus `restLabel`
/// for "NOT a gesture" (hand relaxed, scratching your head...). Every sample is stored in
/// RIGHT-hand space, so a left hand is reflected before it is stored or classified.
///
/// Rejecting (returning nil = "no pose") is derived from the training data, not guessed:
///  - the winner is Rest, or
///  - the distance-weighted vote of the k nearest samples is weak, or
///  - the nearest sample of the winning class is far beyond that class's own spread.
public struct PoseModel: Codable, Sendable, Equatable {
    public static let version = 1
    public static let restLabel = "rest"
    public static let featureCount = 20 * 2 + 5

    /// k of the k-NN.
    static let k = 5
    /// Winner needs at least this share of the (distance-weighted) vote.
    static let minVote = 0.5
    /// Never reject closer than this (feature units: ~1 = one hand-size on one coordinate).
    static let rejectFloor = 0.45
    /// Reject beyond this many times the class's own 95th-percentile distance to its centroid.
    static let rejectSpreadFactor = 1.6
    /// Keep at most this many samples per class (decimated evenly), so a long capture stays cheap.
    public static let maxSamplesPerClass = 150

    public struct Sample: Codable, Sendable, Equatable {
        public var label: String
        public var f: [Float]
        public init(label: String, f: [Float]) { self.label = label; self.f = f }
    }

    public var modelVersion: Int
    public private(set) var samples: [Sample]
    /// label -> reject distance. Derived from `samples`; never saved.
    private var rejectAt: [String: Double] = [:]

    private enum CodingKeys: String, CodingKey { case modelVersion = "version", samples }

    public init(samples: [Sample] = []) {
        modelVersion = Self.version
        self.samples = samples
        rebuild()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelVersion = try c.decode(Int.self, forKey: .modelVersion)
        samples = try c.decode([Sample].self, forKey: .samples).filter { $0.f.count == Self.featureCount }
        rebuild()
    }

    public static func == (a: PoseModel, b: PoseModel) -> Bool { a.modelVersion == b.modelVersion && a.samples == b.samples }

    public var isEmpty: Bool { samples.isEmpty }
    /// Labels that have samples (including Rest).
    public var labels: Set<String> { Set(samples.map(\.label)) }
    public func has(_ label: String) -> Bool { samples.contains { $0.label == label } }
    public func count(_ label: String) -> Int { samples.filter { $0.label == label }.count }

    // MARK: Teaching

    /// Replaces ONLY this label's samples (teaching a pose again never touches the others).
    public mutating func replace(label: String, with features: [[Float]]) {
        samples.removeAll { $0.label == label }
        let good = features.filter { $0.count == Self.featureCount }
        samples += Self.decimate(good, to: Self.maxSamplesPerClass).map { Sample(label: label, f: $0) }
        rebuild()
    }

    public mutating func remove(label: String) {
        samples.removeAll { $0.label == label }
        rebuild()
    }

    static func decimate<T>(_ a: [T], to n: Int) -> [T] {
        guard a.count > n, n > 0 else { return a }
        return (0..<n).map { a[$0 * a.count / n] }
    }

    // MARK: Features

    /// A hand as a fixed-length vector, or nil when the wrist / middle knuckle can't be seen.
    /// Landmarks are moved to the wrist and divided by hand size (wrist -> middle MCP), with the
    /// x axis aspect-corrected; `hand == .left` reflects them into right-hand space. NOT rotation
    /// normalized (thumbs up vs down depends on orientation). Tail: 5 finger straightness scores.
    public static func features(_ frame: LandmarkFrame, hand: Chirality?) -> [Float]? {
        guard frame.confidences[Joint.wrist.rawValue] > GestureEngine.confidenceMin,
              frame.confidences[Joint.middleMCP.rawValue] > GestureEngine.confidenceMin else { return nil }
        // View space (mirrored like a mirror, top-left origin); a left hand is reflected on top of that.
        let flip = hand == .left
        let a = frame.aspect
        let v = frame.viewPoints.map { Point2(flip ? 1 - $0.x : $0.x, $0.y) }
        let w = v[Joint.wrist.rawValue]
        let size = GestureEngine.dist(w, v[Joint.middleMCP.rawValue], a)
        guard size > 1e-6 else { return nil }
        func rel(_ j: Int) -> (x: Double, y: Double) { ((v[j].x - w.x) * a / size, (v[j].y - w.y) / size) }

        var out: [Float] = []
        out.reserveCapacity(featureCount)
        for j in 1..<LandmarkFrame.jointCount { let r = rel(j); out.append(Float(r.x)); out.append(Float(r.y)) }
        // Straightness: base-to-tip distance over the length of the finger's bones (1 = straight, ~0.4 = curled).
        let chains: [[Joint]] = [
            [.thumbCMC, .thumbMP, .thumbIP, .thumbTip], [.indexMCP, .indexPIP, .indexDIP, .indexTip],
            [.middleMCP, .middlePIP, .middleDIP, .middleTip], [.ringMCP, .ringPIP, .ringDIP, .ringTip],
            [.littleMCP, .littlePIP, .littleDIP, .littleTip],
        ]
        for chain in chains {
            var path = 0.0
            for i in 1..<chain.count { path += GestureEngine.dist(v[chain[i - 1].rawValue], v[chain[i].rawValue], a) }
            let direct = GestureEngine.dist(v[chain[0].rawValue], v[chain[chain.count - 1].rawValue], a)
            out.append(Float(path > 1e-9 ? min(direct / path, 1) : 0))
        }
        return out
    }

    // MARK: Classifying

    public struct Result: Sendable, Equatable {
        /// nil = no pose (rejected, or the hand is at rest).
        public var label: String?
        /// 0...1: the winning class's share of the vote (0 when rejected).
        public var confidence: Double
        /// The vote went to the Rest class: the hand is NOT making a gesture (rules must not override that).
        public var isRest = false
    }

    public func classify(_ frame: LandmarkFrame, hand: Chirality?) -> Result {
        guard let f = Self.features(frame, hand: hand) else { return Result(label: nil, confidence: 0) }
        return classify(features: f)
    }

    public func classify(features f: [Float]) -> Result {
        guard !samples.isEmpty, f.count == Self.featureCount else { return Result(label: nil, confidence: 0) }
        // The k nearest samples (partial selection sort: k is tiny).
        var nearest: [(d: Double, label: String)] = []
        for s in samples {
            let d = Self.distance(f, s.f)
            if nearest.count < Self.k { nearest.append((d, s.label)); continue }
            if let worst = nearest.indices.max(by: { nearest[$0].d < nearest[$1].d }), d < nearest[worst].d {
                nearest[worst] = (d, s.label)
            }
        }
        var votes: [String: Double] = [:]
        var total = 0.0
        for n in nearest { let w = 1 / (n.d + 0.05); votes[n.label, default: 0] += w; total += w }
        guard let win = votes.max(by: { $0.value < $1.value }), total > 0 else { return Result(label: nil, confidence: 0) }
        let share = win.value / total
        if win.key == Self.restLabel { return Result(label: nil, confidence: share, isRest: true) }
        if share < Self.minVote { return Result(label: nil, confidence: share) }
        let dMin = nearest.filter { $0.label == win.key }.map(\.d).min() ?? .infinity
        if dMin > (rejectAt[win.key] ?? Self.rejectFloor) { return Result(label: nil, confidence: 0) }
        return Result(label: win.key, confidence: share)
    }

    static func distance(_ a: [Float], _ b: [Float]) -> Double {
        var s: Float = 0
        for i in 0..<a.count { let d = a[i] - b[i]; s += d * d }
        return Double(s).squareRoot()
    }

    /// Per-class reject distance from the data: 1.6 x the class's own p95 distance to its centroid
    /// (never below `rejectFloor`, so a very steady hand doesn't become impossible to match).
    private mutating func rebuild() {
        rejectAt = [:]
        for (label, group) in Dictionary(grouping: samples, by: \.label) {
            let n = Float(group.count)
            var centroid = [Float](repeating: 0, count: Self.featureCount)
            for s in group { for i in 0..<Self.featureCount { centroid[i] += s.f[i] / n } }
            let ds = group.map { Self.distance($0.f, centroid) }.sorted()
            let p95 = ds[min(ds.count - 1, Int(Double(ds.count) * 0.95))]
            rejectAt[label] = max(Self.rejectFloor, Self.rejectSpreadFactor * p95)
        }
    }

    // MARK: Persistence

    public func encoded() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try? enc.encode(self)
    }

    public static func decoded(_ data: Data) -> PoseModel? { try? JSONDecoder().decode(PoseModel.self, from: data) }

    public static func load(_ url: URL) -> PoseModel? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return decoded(d)
    }

    public func save(to url: URL) throws {
        guard let d = encoded() else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: url, options: .atomic)
    }
}
