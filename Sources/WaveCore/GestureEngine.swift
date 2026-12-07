import Foundation

/// A static hand shape.
public enum Pose: Sendable, Hashable {
    case none, openPalm, point, peace, three, callMe, fist, thumbUp, thumbDown
    /// A gesture the user taught (only the personal `PoseModel` produces it), keyed by its id.
    case custom(String)

    public var label: String {
        switch self {
        case .none: return "No pose"
        case .openPalm: return "Open palm"
        case .point: return "One finger"
        case .peace: return "Peace sign"
        case .three: return "Three fingers"
        case .callMe: return "Call me"
        case .fist: return "Fist"
        case .thumbUp: return "Thumbs up"
        case .thumbDown: return "Thumbs down"
        case .custom: return "Your gesture"
        }
    }
}

/// Wave is POSES ONLY: every gesture is a held hand shape, nothing depends on motion.
public enum GestureEvent: Sendable, Equatable {
    case oneFinger
    case peace
    case fist
    /// Thumbs up / down: first step after a short hold, then repeats while held (isRepeat = true).
    case thumbUp(isRepeat: Bool)
    case thumbDown(isRepeat: Bool)
    case three
    case callMe
    /// Open palm held steady (default action: the panic site).
    case openPalm
    /// A taught gesture held steady (fires once per raise, like the built-ins).
    case custom(String)
    /// Sent EVERY frame while a pose in `GestureConfig.heldPoses` stays held past its hold time:
    /// `since` = seconds since the hold completed, `dt` = seconds since the previous frame.
    /// Used by "while held" actions (smooth scrolling). Stops the very frame the pose drops.
    case held(Pose, since: Double, dt: Double)
}

public struct GestureConfig: Sendable, Equatable {
    /// 0 = Relaxed (longer holds) ... 1 = Snappy (shorter holds). Default 0.8 = the forgiving end.
    public var sensitivity: Double = 0.8
    public var oneFingerEnabled = true
    public var peaceEnabled = true
    public var fistEnabled = true
    public var thumbUpEnabled = true
    public var thumbDownEnabled = true
    /// Poses that should stream `.held` events (set from the actions mapped to them).
    public var heldPoses: Set<Pose> = []
    public var threeEnabled = true
    public var callMeEnabled = true
    public var openPalmEnabled = true
    /// Which hand Wave acts on (Vision chirality; the other hand is ignored). nil = any hand, which
    /// is exactly the pre-1.4 behaviour. A frame with unknown chirality is always accepted. A `.left`
    /// hand is also reflected into right-hand space before the personal model sees it.
    public var dominantHand: Chirality?
    /// The user's taught poses. nil / empty = rules only (exactly the pre-1.4 behaviour).
    public var model: PoseModel?
    /// Ids of taught gestures that have an action (the rest never fire).
    public var customEnabled: Set<String> = []

    public init() {}

    /// Multiplier on hold times: 1.6 (relaxed) ... 0.6 (snappy). Default sensitivity gives 0.8.
    public var scale: Double { 1.6 - 1.0 * min(max(sensitivity, 0), 1) }
}

/// The brain. PURE Swift, no frameworks, time is injected via frame timestamps.
/// A pose fires its event once per raise after it has been held (and stable) long enough;
/// lower it (any other pose, or no hand) to arm it again. Thumbs repeat while held.
public struct GestureEngine: Sendable {
    /// Pixels per second of "scroll while held": starts moderate, eases up to full speed after ~1 s.
    public static func heldScrollSpeed(since: Double) -> Double {
        let k = min(max(since / 1.0, 0), 1)
        let eased = k * k * (3 - 2 * k)               // smoothstep
        return 600 + (1500 - 600) * eased
    }

    // Frame filtering
    static let confidenceMin: Float = 0.2
    static let minHandSize = 0.025           // wrist->middle MCP, frame-height units. Smaller = too far away.
    static let settleTime = 0.1              // hand must be in view this long before anything fires
    static let handLostGap = 0.3
    // Pose stability: a pose must persist this many frames AND this long before it counts.
    static let stableFrames = 2
    static let stableMinTime = 0.03
    // Finger tests
    static let extendedMargin = 0.12
    static let reach = 0.65                  // tip this far (x hand size) from its own knuckle = straight
    static let straightCos = -0.77           // PIP angle > ~140 degrees
    static let thumbSignReach = 0.5          // thumbs up/down: tip this far from index MCP...
    static let thumbVertical = 0.7           // ...and within ~45 degrees of vertical
    // Holds (seconds, before the sensitivity scale; at the default scale 0.8 they are the quoted values)
    static let pointHold = 0.19              // ~0.15 s
    static let peaceHold = 0.25              // ~0.2 s
    static let fistHold = 0.25               // ~0.2 s
    static let thumbHold = 0.25              // ~0.2 s, then repeats
    static let thumbRepeat = 0.25            // absolute
    static let openPalmHold = 0.5            // ~0.4 s: deliberate, but the panic site shouldn't crawl to open
    static let thumbReach = 0.5              // thumb tip to index MCP, x hand size: "thumb out"
    static let threeHold = 0.25              // ~0.2 s
    static let callMeHold = 0.25             // ~0.2 s
    static let customHold = 0.25             // ~0.2 s

    public var config: GestureConfig
    public private(set) var stablePose: Pose = .none
    /// 0...1 while an open palm is being held toward its (long) hold; nil otherwise. Drives the HUD ring.
    public private(set) var palmProgress: Double?
    /// The pose being held toward its action and how far along it is (0...1); nil when nothing is
    /// filling. Drives the HUD bubble's ring.
    public private(set) var holdProgress: (pose: Pose, fraction: Double)?
    /// The latest frame's call (source + confidence), for the Practice tag and bar.
    public private(set) var lastCall: Call?

    private var presentSince: TimeInterval?
    private var candidate: Pose = .none
    private var candidateCount = 0
    private var candidateSince: TimeInterval = 0
    private var stableSince: TimeInterval = 0
    private var lastSeen: TimeInterval?
    private var prevFrameT: TimeInterval?
    private var fired = false                // this raise already fired (not for thumbs)
    private var nextThumbAt: TimeInterval?

    public init(config: GestureConfig = GestureConfig()) { self.config = config }

    /// Forget everything (camera restarted, Wave toggled).
    public mutating func reset() {
        stablePose = .none
        candidate = .none; candidateCount = 0
        presentSince = nil; lastSeen = nil
        fired = false; nextThumbAt = nil
        palmProgress = nil
        holdProgress = nil
        lastCall = nil
        prevFrameT = nil
    }

    // MARK: - Classification

    static func dist(_ a: Point2, _ b: Point2, _ aspect: Double) -> Double {
        hypot((a.x - b.x) * aspect, a.y - b.y)
    }

    public enum Visibility: Sendable { case ok, tooSmall, cutOff }

    /// Is this a usable hand? Reject only clear junk: far away, or actually out of the frame
    /// (wrist outside it, or three or more fingertips outside it).
    public static func assess(_ frame: LandmarkFrame) -> (vis: Visibility, size: Double) {
        let v = frame.viewPoints
        let c = frame.confidences
        guard c[Joint.wrist.rawValue] > confidenceMin, c[Joint.middleMCP.rawValue] > confidenceMin else {
            return (.tooSmall, 0)
        }
        let size = dist(v[Joint.wrist.rawValue], v[Joint.middleMCP.rawValue], frame.aspect)
        if size < minHandSize { return (.tooSmall, size) }
        func out(_ p: Point2) -> Bool { p.x < 0 || p.x > 1 || p.y < 0 || p.y > 1 }
        if out(v[Joint.wrist.rawValue]) { return (.cutOff, size) }
        let tips: [Joint] = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        if tips.filter({ out(v[$0.rawValue]) }).count >= 3 { return (.cutOff, size) }
        return (.ok, size)
    }

    /// Classify one frame's pose (does not apply visibility rules).
    ///
    /// Each finger gets three independent "is it straight?" votes (tip beyond the knuckle as seen
    /// from the wrist, a nearly straight PIP joint, the tip far from its own knuckle); two of three
    /// means up. Majority voting keeps poses lenient (one noisy joint can't break a pose) yet clearly
    /// separates one finger / peace / rock-on / fist.
    public static func classify(_ frame: LandmarkFrame) -> (pose: Pose, handSize: Double) {
        let p = frame.viewPoints
        let c = frame.confidences
        let a = frame.aspect
        func ok(_ j: Joint) -> Bool { c[j.rawValue] > confidenceMin }
        func pt(_ j: Joint) -> Point2 { p[j.rawValue] }

        guard ok(.wrist), ok(.middleMCP) else { return (.none, 0) }
        let size = dist(pt(.wrist), pt(.middleMCP), a)
        guard size >= 0.015 else { return (.none, size) }

        /// nil = can't tell (joints not visible enough).
        func isUp(_ mcp: Joint, _ pip: Joint, _ dip: Joint, _ tip: Joint) -> Bool? {
            guard ok(pip), ok(tip) else { return nil }
            var votes = 0
            if dist(pt(.wrist), pt(tip), a) > dist(pt(.wrist), pt(pip), a) + extendedMargin * size { votes += 1 }
            if ok(mcp) {
                if dist(pt(mcp), pt(tip), a) > reach * size { votes += 1 }
                if ok(dip) {
                    let u = ((pt(mcp).x - pt(pip).x) * a, pt(mcp).y - pt(pip).y)
                    let w = ((pt(dip).x - pt(pip).x) * a, pt(dip).y - pt(pip).y)
                    let n = hypot(u.0, u.1) * hypot(w.0, w.1)
                    if n > 1e-9, (u.0 * w.0 + u.1 * w.1) / n < straightCos { votes += 1 }
                }
            }
            return votes >= 2
        }
        let index = isUp(.indexMCP, .indexPIP, .indexDIP, .indexTip)
        let middle = isUp(.middleMCP, .middlePIP, .middleDIP, .middleTip)
        let ring = isUp(.ringMCP, .ringPIP, .ringDIP, .ringTip)
        let little = isUp(.littleMCP, .littlePIP, .littleDIP, .littleTip)
        // Unknown fingers count as down (curled) so a partly hidden hand still reads.
        let i = index ?? false, m = middle ?? false, r = ring ?? false, l = little ?? false

        // Thumb "clearly out": its tip well away from the index knuckle.
        let thumbOK = ok(.thumbTip) && ok(.indexMCP)
        let reachD = thumbOK ? dist(pt(.thumbTip), pt(.indexMCP), a) : 0
        let thumbOut = thumbOK && reachD > thumbReach * size

        switch (i, m, r, l) {
        case (true, true, true, true):
            return (thumbOut ? .openPalm : .none, size)     // all FIVE clearly extended, or nothing
        case (true, false, false, false): return (.point, size)
        case (true, true, false, false): return (.peace, size)
        case (true, true, true, false): return (.three, size)
        case (false, false, false, true): return (thumbOut ? .callMe : .none, size)   // thumb + pinky out
        case (false, false, false, false):
            // Need positive evidence of a closed hand: at least three fingers actually seen as curled.
            guard [index, middle, ring, little].filter({ $0 == false }).count >= 3 else { return (.none, size) }
            if thumbOK, reachD > thumbSignReach * size {
                let dy = pt(.thumbTip).y - pt(.indexMCP).y
                if abs(dy) > thumbVertical * reachD { return (dy < 0 ? .thumbUp : .thumbDown, size) }
                return (.none, size)           // thumb out sideways: neither fist nor thumbs
            }
            return (.fist, size)
        default:
            return (.none, size)
        }
    }

    /// Where a call came from (the Practice "learned / rules" tag).
    public enum Source: Sendable, Equatable { case rules, learned }

    /// One frame's recognised pose, how it was decided, and (learned only) how sure the vote was.
    public struct Call: Sendable, Equatable {
        public var pose: Pose
        public var source: Source
        public var confidence: Double?
    }

    /// The personal model decides among the poses it was taught; any built-in pose it has no
    /// samples for still comes from the rules. No model = the rules, exactly as before.
    public static func recognize(_ frame: LandmarkFrame, config: GestureConfig) -> Call {
        let rule = classify(frame).pose
        guard let model = config.model, !model.isEmpty else { return Call(pose: rule, source: .rules, confidence: nil) }
        let r = model.classify(frame, hand: config.dominantHand)
        if let label = r.label, let kind = GestureKind(rawValue: label) {
            if case .custom(let id) = kind, !config.customEnabled.contains(id) {
                return Call(pose: .none, source: .learned, confidence: 0)
            }
            return Call(pose: kind.pose, source: .learned, confidence: r.confidence)
        }
        if rule != .none, !r.isRest, !model.has(GestureKind.kind(for: rule).modelLabel) {
            return Call(pose: rule, source: .rules, confidence: nil)
        }
        return Call(pose: .none, source: .learned, confidence: r.confidence)
    }

    // MARK: - Processing

    /// A frame with no usable hand (none seen, too far, out of the frame).
    public mutating func processNoHand(at t: TimeInterval) -> [GestureEvent] {
        if let seen = lastSeen, t - seen > Self.handLostGap { reset() }
        return []
    }

    public mutating func process(_ frame: LandmarkFrame) -> [GestureEvent] {
        let t = frame.time
        guard Self.assess(frame).vis == .ok else { return processNoHand(at: t) }
        // Only the chosen hand acts. Unknown chirality is accepted: never block on missing data.
        if let want = config.dominantHand, let got = frame.chirality, got != want { return processNoHand(at: t) }
        let prevT = prevFrameT
        prevFrameT = t

        if let seen = lastSeen, t - seen > Self.handLostGap { reset() }
        if presentSince == nil { presentSince = t }
        lastSeen = t

        let call = Self.recognize(frame, config: config)
        lastCall = call
        let pose = call.pose
        if pose == candidate { candidateCount += 1 }
        else { candidate = pose; candidateCount = 1; candidateSince = t }
        if candidateCount >= Self.stableFrames, t - candidateSince >= Self.stableMinTime, stablePose != candidate {
            stablePose = candidate
            stableSince = candidateSince
            fired = false                    // a new pose = a new raise
            nextThumbAt = nil
        }

        // Only a hand that has been in view a moment, in a settled pose this very frame, acts.
        guard let since = presentSince, t - since >= Self.settleTime,
              pose == stablePose, candidateCount >= 2 else { palmProgress = nil; holdProgress = nil; return [] }

        let held = t - stableSince
        let k = config.scale
        palmProgress = (stablePose == .openPalm && config.openPalmEnabled && !fired)
            ? min(max(held / (Self.openPalmHold * k), 0), 1) : nil
        func once(_ hold: Double, _ enabled: Bool, _ e: GestureEvent) -> [GestureEvent] {
            guard enabled, !fired, held >= hold * k else { return [] }
            fired = true
            return [e]
        }
        var out: [GestureEvent]
        switch stablePose {
        case .point: out = once(Self.pointHold, config.oneFingerEnabled, .oneFinger)
        case .peace: out = once(Self.peaceHold, config.peaceEnabled, .peace)
        case .fist: out = once(Self.fistHold, config.fistEnabled, .fist)
        case .three: out = once(Self.threeHold, config.threeEnabled, .three)
        case .callMe: out = once(Self.callMeHold, config.callMeEnabled, .callMe)
        case .openPalm: out = once(Self.openPalmHold, config.openPalmEnabled, .openPalm)
        case .thumbUp: out = thumb(up: true, t, held, config.thumbUpEnabled)
        case .thumbDown: out = thumb(up: false, t, held, config.thumbDownEnabled)
        case .custom(let id): out = once(Self.customHold, config.customEnabled.contains(id), .custom(id))
        case .none: out = []
        }
        // Ring for the HUD bubble: fills toward the hold time, ends the moment the pose fires.
        let isThumb = stablePose == .thumbUp || stablePose == .thumbDown
        let need = Self.holdTime(stablePose) * k
        if enabled(stablePose), isThumb ? held < need : !fired {
            holdProgress = (stablePose, min(max(held / need, 0), 1))
        } else { holdProgress = nil }
        // "While held" streaming (smooth scrolling): every frame once the pose's hold time has passed.
        if config.heldPoses.contains(stablePose) {
            let since = held - Self.holdTime(stablePose) * k
            if since >= 0 { out.append(.held(stablePose, since: since, dt: min(max(t - (prevT ?? t), 0), 0.1))) }
        }
        return out
    }

    static func holdTime(_ p: Pose) -> Double {
        switch p {
        case .point: return pointHold
        case .peace: return peaceHold
        case .fist: return fistHold
        case .three: return threeHold
        case .callMe: return callMeHold
        case .openPalm: return openPalmHold
        case .thumbUp, .thumbDown: return thumbHold
        case .custom: return customHold
        case .none: return .infinity
        }
    }

    private func enabled(_ p: Pose) -> Bool {
        switch p {
        case .point: return config.oneFingerEnabled
        case .peace: return config.peaceEnabled
        case .fist: return config.fistEnabled
        case .three: return config.threeEnabled
        case .callMe: return config.callMeEnabled
        case .openPalm: return config.openPalmEnabled
        case .thumbUp: return config.thumbUpEnabled
        case .thumbDown: return config.thumbDownEnabled
        case .custom(let id): return config.customEnabled.contains(id)
        case .none: return false
        }
    }

    private mutating func thumb(up: Bool, _ t: TimeInterval, _ held: Double, _ enabled: Bool) -> [GestureEvent] {
        guard enabled else { return [] }
        let first = stableSince + Self.thumbHold * config.scale
        let due = nextThumbAt ?? first
        guard t >= due else { nextThumbAt = due; return [] }
        let isRepeat = due > first + 1e-9
        nextThumbAt = due + Self.thumbRepeat
        if nextThumbAt! < t { nextThumbAt = t + Self.thumbRepeat }   // never burst to "catch up"
        return [up ? .thumbUp(isRepeat: isRepeat) : .thumbDown(isRepeat: isRepeat)]
    }
}
