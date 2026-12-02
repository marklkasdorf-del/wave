import Foundation
@testable import WaveCore

/// Builds synthetic hands. Geometry is authored in "hand units" (wrist->middle MCP = 1, up = -y)
/// then placed in the frame in view space (mirrored, top-left origin) and finally converted to
/// RAW Vision coordinates (bottom-left, unmirrored) so tests exercise the real conversion.
struct SynthHand {
    enum Shape: CaseIterable {
        case palm, palmNoThumb, point, pointThumbOut, peace, three, callMe, fist, thumbUp, thumbDown, ambiguous
    }

    static let aspect = 4.0 / 3.0

    static func offsets(_ shape: Shape) -> [Point2] {
        var o = [Point2](repeating: Point2(0, 0), count: 21)
        func set(_ j: Joint, _ x: Double, _ y: Double) { o[j.rawValue] = Point2(x, y) }
        set(.wrist, 0, 0)
        let fingers: [(Joint, Joint, Joint, Joint, Double, Double)] = [
            (.indexMCP, .indexPIP, .indexDIP, .indexTip, 0.30, -0.95),
            (.middleMCP, .middlePIP, .middleDIP, .middleTip, 0.0, -1.0),
            (.ringMCP, .ringPIP, .ringDIP, .ringTip, -0.28, -0.95),
            (.littleMCP, .littlePIP, .littleDIP, .littleTip, -0.52, -0.85),
        ]
        let up: Set<Int>
        switch shape {
        case .palm, .palmNoThumb: up = [0, 1, 2, 3]
        case .point, .pointThumbOut: up = [0]
        case .peace: up = [0, 1]
        case .three: up = [0, 1, 2]
        case .callMe: up = [3]
        case .fist, .thumbUp, .thumbDown: up = []
        case .ambiguous: up = [0, 2]
        }
        for (i, f) in fingers.enumerated() {
            let (mcp, pip, dip, tip, x, y) = f
            set(mcp, x, y)
            if up.contains(i) { set(pip, x, y - 0.45); set(dip, x, y - 0.7); set(tip, x, y - 0.95) }
            else { set(pip, x, y - 0.35); set(dip, x, y - 0.1); set(tip, x, y + 0.15) }
        }
        set(.thumbCMC, 0.35, -0.25)
        switch shape {
        case .palm, .pointThumbOut, .callMe, .ambiguous:
            set(.thumbMP, 0.6, -0.5); set(.thumbIP, 0.8, -0.7); set(.thumbTip, 1.0, -0.7)
        case .thumbUp:
            set(.thumbMP, 0.5, -0.6); set(.thumbIP, 0.5, -1.2); set(.thumbTip, 0.45, -1.75)
        case .thumbDown:
            set(.thumbMP, 0.5, -0.4); set(.thumbIP, 0.5, -0.2); set(.thumbTip, 0.45, -0.15)
        default:   // tucked
            set(.thumbMP, 0.35, -0.5); set(.thumbIP, 0.5, -0.5); set(.thumbTip, 0.2, -0.7)
        }
        return o
    }

    /// wrist = wrist position in view space (0...1, top-left origin). size = hand size as a
    /// fraction of frame height.
    static func frame(_ shape: Shape, at t: TimeInterval, wrist: Point2, size: Double = 0.15,
                      confidence: Float = 1, chirality: Chirality? = .left) -> LandmarkFrame {
        let pts = offsets(shape).map { o -> Point2 in
            LandmarkFrame.toVision(Point2(wrist.x + o.x * size / aspect, wrist.y + o.y * size))
        }
        return LandmarkFrame(time: t, points: pts, confidences: Array(repeating: confidence, count: 21),
                             aspect: aspect, chirality: chirality)
    }
}

/// Drives an engine and records every event with its timestamp.
struct Rig {
    var engine: GestureEngine
    var t: TimeInterval = 100
    var log: [(t: TimeInterval, e: GestureEvent)] = []
    let fps: Double

    init(config: GestureConfig = GestureConfig(), fps: Double = 30) { engine = GestureEngine(config: config); self.fps = fps }

    var events: [GestureEvent] { log.map(\.e) }
    func count(_ pred: (GestureEvent) -> Bool) -> Int { events.filter(pred).count }

    mutating func feed(_ f: LandmarkFrame) { for e in engine.process(f) { log.append((f.time, e)) } }

    /// Hold a shape still for `seconds`.
    mutating func hold(_ shape: SynthHand.Shape, _ seconds: Double, at wrist: Point2 = Point2(0.5, 0.7),
                       size: Double = 0.15, confidence: Float = 1) {
        let n = max(1, Int((seconds * fps).rounded()))
        for _ in 0..<n {
            t += 1 / fps
            feed(SynthHand.frame(shape, at: t, wrist: wrist, size: size, confidence: confidence))
        }
    }

    /// No hand visible.
    mutating func empty(_ seconds: Double) {
        let n = max(1, Int((seconds * fps).rounded()))
        for _ in 0..<n { t += 1 / fps; for e in engine.processNoHand(at: t) { log.append((t, e)) } }
    }
}

extension GestureEvent {
    var isThumbUp: Bool { if case .thumbUp = self { return true }; return false }
    var isThumbDown: Bool { if case .thumbDown = self { return true }; return false }
    var isThumb: Bool { isThumbUp || isThumbDown }
}

extension SynthHand.Shape {
    /// The event a shape should fire when held (nil = fires nothing).
    var expectedEvent: GestureEvent? {
        switch self {
        case .palm: return .openPalm
        case .point, .pointThumbOut: return .oneFinger
        case .peace: return .peace
        case .three: return .three
        case .callMe: return .callMe
        case .fist: return .fist
        case .thumbUp: return .thumbUp(isRepeat: false)
        case .thumbDown: return .thumbDown(isRepeat: false)
        case .palmNoThumb, .ambiguous: return nil
        }
    }
    /// Seconds comfortably longer than that pose's hold.
    var holdLong: Double { self == .palm ? 1.4 : 0.6 }
}
