import Foundation

public struct Point2: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// The 21 hand landmarks, in the same order Vision reports them.
public enum Joint: Int, CaseIterable, Sendable {
    case wrist = 0
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case littleMCP, littlePIP, littleDIP, littleTip
}

public enum Chirality: Sendable, Hashable, Codable {
    case left, right
    public var opposite: Chirality { self == .left ? .right : .left }
}

/// One timestamped hand observation.
///
/// COORDINATES: `points` are exactly what Vision gives us: normalized 0...1, origin at the
/// BOTTOM-LEFT of the *unmirrored* camera image (y grows upward). The engine converts to
/// "view space" (mirrored like a mirror, origin top-left, y grows downward) via `viewPoints`.
public struct LandmarkFrame: Sendable {
    public static let jointCount = 21

    public var time: TimeInterval
    public var points: [Point2]
    public var confidences: [Float]
    /// Image width / height (e.g. 4/3). Needed so distances are measured in true proportion.
    public var aspect: Double
    /// Which hand Vision thinks this is (anatomical). nil = unknown; palm-facing checks are skipped.
    public var chirality: Chirality?

    public init(time: TimeInterval, points: [Point2], confidences: [Float]? = nil, aspect: Double = 4.0 / 3.0,
                chirality: Chirality? = nil) {
        self.chirality = chirality
        precondition(points.count == LandmarkFrame.jointCount, "need 21 landmarks")
        self.time = time
        self.points = points
        self.confidences = confidences ?? Array(repeating: 1, count: LandmarkFrame.jointCount)
        self.aspect = aspect
    }

    /// Vision point (bottom-left origin, unmirrored) -> view point (top-left origin, mirrored).
    public static func toView(_ p: Point2) -> Point2 { Point2(1 - p.x, 1 - p.y) }
    /// Inverse of `toView` (it is its own inverse).
    public static func toVision(_ p: Point2) -> Point2 { Point2(1 - p.x, 1 - p.y) }

    public var viewPoints: [Point2] { points.map(LandmarkFrame.toView) }

    /// The same hand reflected left <-> right (every x -> 1 - x) with its chirality flipped. Wave
    /// reflects a left hand into right-hand space so one model / one rule set serves both.
    public func mirrored() -> LandmarkFrame {
        LandmarkFrame(time: time, points: points.map { Point2(1 - $0.x, $0.y) }, confidences: confidences,
                      aspect: aspect, chirality: chirality?.opposite)
    }
}

public enum HandSkeleton {
    /// Bones to draw, as joint-index pairs.
    public static let bones: [(Int, Int)] = [
        (0, 1), (1, 2), (2, 3), (3, 4),
        (0, 5), (5, 6), (6, 7), (7, 8),
        (0, 9), (9, 10), (10, 11), (11, 12),
        (0, 13), (13, 14), (14, 15), (15, 16),
        (0, 17), (17, 18), (18, 19), (19, 20),
        (5, 9), (9, 13), (13, 17),
    ]
}
