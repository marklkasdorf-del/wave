import XCTest
@testable import WaveCore

/// Deterministic noise so "real-ish" training data is reproducible.
struct SeededRandom {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    mutating func signed(_ amp: Double) -> Double { (next() * 2 - 1) * amp }
}

enum ModelFixtures {
    /// `n` jittered frames of a shape: a little tracking noise, hand wandering, size changes.
    static func frames(_ shape: SynthHand.Shape, n: Int = 40, seed: UInt64, chirality: Chirality? = .right) -> [LandmarkFrame] {
        var rng = SeededRandom(state: seed)
        return (0..<n).map { i in
            var f = SynthHand.frame(shape, at: Double(i) / 30,
                                    wrist: Point2(0.5 + rng.signed(0.1), 0.65 + rng.signed(0.08)),
                                    size: 0.15 + rng.signed(0.03), chirality: chirality)
            for j in 0..<f.points.count {
                f.points[j] = Point2(f.points[j].x + rng.signed(0.003), f.points[j].y + rng.signed(0.003))
            }
            return f
        }
    }

    static func features(_ shape: SynthHand.Shape, seed: UInt64, hand: Chirality? = .right) -> [[Float]] {
        frames(shape, seed: seed).compactMap { PoseModel.features($0, hand: hand) }
    }

    static let taught: [(SynthHand.Shape, String)] = [
        (.point, "point"), (.peace, "peace"), (.fist, "fist"), (.thumbUp, "thumbUp"), (.thumbDown, "thumbDown"),
        (.three, "three"), (.callMe, "callMe"), (.palm, "openPalm"),
    ]

    /// All eight built-ins + a Rest class (relaxed, in-between hands).
    static func fullModel(hand: Chirality? = .right) -> PoseModel {
        var m = PoseModel()
        for (i, (shape, label)) in taught.enumerated() {
            m.replace(label: label, with: features(shape, seed: UInt64(10 + i), hand: hand))
        }
        m.replace(label: PoseModel.restLabel,
                  with: features(.palmNoThumb, seed: 90, hand: hand))
        return m
    }

    static func garbage(seed: UInt64) -> LandmarkFrame {
        var rng = SeededRandom(state: seed)
        let pts = (0..<21).map { _ in Point2(0.5 + rng.signed(0.12), 0.5 + rng.signed(0.12)) }
        return LandmarkFrame(time: 0, points: pts, aspect: SynthHand.aspect, chirality: .right)
    }
}

final class PoseModelTests: XCTestCase {
    func testLeftHandFeaturesEqualMirroredRight() {
        for shape in SynthHand.Shape.allCases {
            let right = SynthHand.frame(shape, at: 0, wrist: Point2(0.45, 0.7), chirality: .right)
            let left = right.mirrored()
            XCTAssertEqual(left.chirality, .left)
            let a = PoseModel.features(right, hand: .right)!
            let b = PoseModel.features(left, hand: .left)!
            XCTAssertEqual(a.count, PoseModel.featureCount)
            for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-5, "\(shape)") }
        }
    }

    func testFeaturesIgnorePositionAndSizeButNotOrientation() {
        let a = PoseModel.features(SynthHand.frame(.fist, at: 0, wrist: Point2(0.3, 0.6), size: 0.1), hand: .right)!
        let b = PoseModel.features(SynthHand.frame(.fist, at: 0, wrist: Point2(0.6, 0.8), size: 0.25), hand: .right)!
        XCTAssertLessThan(PoseModel.distance(a, b), 0.01)
        let up = PoseModel.features(SynthHand.frame(.thumbUp, at: 0, wrist: Point2(0.5, 0.7)), hand: .right)!
        let down = PoseModel.features(SynthHand.frame(.thumbDown, at: 0, wrist: Point2(0.5, 0.7)), hand: .right)!
        XCTAssertGreaterThan(PoseModel.distance(up, down), 1)
    }

    func testUnseenWristGivesNoFeatures() {
        let f = SynthHand.frame(.fist, at: 0, wrist: Point2(0.5, 0.7), confidence: 0.05)
        XCTAssertNil(PoseModel.features(f, hand: .right))
    }

    func testKNNPicksTheRightClassOnFreshHands() {
        let m = ModelFixtures.fullModel()
        for (i, (shape, label)) in ModelFixtures.taught.enumerated() {
            for f in ModelFixtures.frames(shape, n: 15, seed: UInt64(500 + i)) {
                let r = m.classify(f, hand: .right)
                XCTAssertEqual(r.label, label, "\(shape)")
                XCTAssertGreaterThan(r.confidence, 0.5)
            }
        }
    }

    func testRestClassAndFarAwayHandsRejectToNone() {
        let m = ModelFixtures.fullModel()
        for shape in [SynthHand.Shape.palmNoThumb, .ambiguous] {   // taught Rest, and an untaught odd shape
            for f in ModelFixtures.frames(shape, n: 15, seed: 700) {
                XCTAssertNil(m.classify(f, hand: .right).label, "rest \(shape)")
            }
        }
        for seed in 0..<20 { XCTAssertNil(m.classify(ModelFixtures.garbage(seed: UInt64(seed)), hand: .right).label) }
    }

    func testEmptyModelNeverClassifies() {
        XCTAssertNil(PoseModel().classify(SynthHand.frame(.fist, at: 0, wrist: Point2(0.5, 0.7)), hand: .right).label)
    }

    func testTeachingAgainReplacesOnlyThatPose() {
        var m = ModelFixtures.fullModel()
        let fistBefore = m.count("fist"), peaceBefore = m.count("peace")
        m.replace(label: "fist", with: ModelFixtures.features(.fist, seed: 77))
        XCTAssertEqual(m.count("peace"), peaceBefore)
        XCTAssertEqual(m.count("fist"), fistBefore)        // replaced, not appended
        m.remove(label: "fist")
        XCTAssertFalse(m.has("fist"))
        XCTAssertTrue(m.has("peace"))
    }

    func testLongCapturesAreDecimated() {
        var m = PoseModel()
        let many = (0..<600).map { _ in ModelFixtures.features(.fist, seed: 1)[0] }
        m.replace(label: "fist", with: many)
        XCTAssertEqual(m.count("fist"), PoseModel.maxSamplesPerClass)
    }

    func testLeftHandedModelWorksOnLeftHands() {
        // Taught left-handed (frames mirrored into right space); a mirrored fresh hand still classifies.
        let m = ModelFixtures.fullModel(hand: .left)
        for (i, (shape, label)) in ModelFixtures.taught.enumerated() {
            for f in ModelFixtures.frames(shape, n: 5, seed: UInt64(900 + i), chirality: .left) {
                XCTAssertEqual(m.classify(f, hand: .left).label, label)
            }
        }
    }

    func testModelJSONRoundTrip() throws {
        let m = ModelFixtures.fullModel()
        let data = try XCTUnwrap(m.encoded())
        let back = try XCTUnwrap(PoseModel.decoded(data))
        XCTAssertEqual(back, m)
        let probe = ModelFixtures.frames(.peace, n: 3, seed: 5)
        for f in probe { XCTAssertEqual(back.classify(f, hand: .right), m.classify(f, hand: .right)) }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wave-model-\(UUID().uuidString)/model.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try m.save(to: url)
        XCTAssertEqual(PoseModel.load(url), m)
        XCTAssertNil(PoseModel.decoded(Data("nope".utf8)))
    }
}

final class LearnedEngineTests: XCTestCase {
    func testNoModelBehavesLikeRules() {
        func run(_ cfg: GestureConfig) -> [GestureEvent] {
            var r = Rig(config: cfg)
            for s in [SynthHand.Shape.fist, .point, .peace, .thumbUp, .palm] { r.hold(s, s.holdLong); r.empty(0.5) }
            return r.events
        }
        var emptyModel = GestureConfig(); emptyModel.model = PoseModel()
        XCTAssertEqual(run(GestureConfig()), run(emptyModel))
        XCTAssertFalse(run(GestureConfig()).isEmpty)
    }

    func testCustomClassFiresAnEvent() {
        // Index + ring up (`.ambiguous`): the rules call it nothing, so only the model can fire it.
        var m = ModelFixtures.fullModel()
        m.replace(label: GestureKind.custom("zz").modelLabel, with: ModelFixtures.features(.ambiguous, seed: 3))
        var cfg = GestureConfig(); cfg.model = m; cfg.customEnabled = ["zz"]
        var r = Rig(config: cfg)
        r.hold(.ambiguous, 0.6, at: Point2(0.5, 0.7))
        XCTAssertEqual(r.events, [.custom("zz")])
        r.empty(0.5)
        r.hold(.ambiguous, 0.6)
        XCTAssertEqual(r.count { $0 == .custom("zz") }, 2, "fires once per raise")

        var off = cfg; off.customEnabled = []
        var r2 = Rig(config: off)
        r2.hold(.ambiguous, 0.8)
        XCTAssertEqual(r2.events, [])
    }

    func testModelOverridesRulesForTaughtPosesAndRulesCoverTheRest() {
        // Only the fist is taught. The point (untaught) still comes from the rules.
        var m = PoseModel()
        m.replace(label: "fist", with: ModelFixtures.features(.fist, seed: 8))
        m.replace(label: PoseModel.restLabel, with: ModelFixtures.features(.palmNoThumb, seed: 9))
        var cfg = GestureConfig(); cfg.model = m
        var r = Rig(config: cfg)
        r.hold(.fist, 0.6); r.empty(0.5)
        r.hold(.point, 0.6)
        XCTAssertEqual(r.events, [.fist, .oneFinger])
        XCTAssertEqual(GestureEngine.recognize(SynthHand.frame(.fist, at: 0, wrist: Point2(0.5, 0.7)), config: cfg).source, .learned)
        XCTAssertEqual(GestureEngine.recognize(SynthHand.frame(.point, at: 0, wrist: Point2(0.5, 0.7)), config: cfg).source, .rules)
    }

    func testRestHandNeverFiresEvenIfRulesWould() {
        // A taught Rest hand that the rules would call a fist: Rest wins, and the untaught-pose rule fallback stays quiet.
        var m = PoseModel()
        m.replace(label: "point", with: ModelFixtures.features(.pointThumbOut, seed: 4))
        m.replace(label: PoseModel.restLabel, with: ModelFixtures.features(.fist, seed: 5))
        var cfg = GestureConfig(); cfg.model = m
        var r = Rig(config: cfg)
        r.hold(.fist, 0.8)
        XCTAssertEqual(r.events, [], "taught Rest wins over the rule classifier's fist")
    }

    func testOnlyTheChosenHandActs() {
        var cfg = GestureConfig(); cfg.dominantHand = .right
        func run(_ ch: Chirality?) -> [GestureEvent] {
            var r = Rig(config: cfg)
            for _ in 0..<20 { r.t += 1.0 / 30; r.feed(SynthHand.frame(.fist, at: r.t, wrist: Point2(0.5, 0.7), chirality: ch)) }
            return r.events
        }
        XCTAssertEqual(run(.right), [.fist])
        XCTAssertEqual(run(.left), [], "the other hand (trackpad hand) is ignored")
        XCTAssertEqual(run(nil), [.fist], "unknown chirality is accepted")
        cfg.dominantHand = nil
        XCTAssertEqual(run(.left), [.fist], "no preference = any hand, as before")
    }

    func testLeftHandedUserWithModelFiresOnLeftHand() {
        var cfg = GestureConfig(); cfg.dominantHand = .left; cfg.model = ModelFixtures.fullModel(hand: .left)
        var r = Rig(config: cfg)
        for f in ModelFixtures.frames(.peace, n: 20, seed: 321, chirality: .left) {
            r.t += 1.0 / 30
            var g = f; g.time = r.t
            r.feed(g)
        }
        XCTAssertEqual(r.events, [.peace])
    }

    func testHoldProgressFillsThenClears() {
        var r = Rig()
        var seen: [Double] = []
        for _ in 0..<12 {
            r.hold(.fist, 1.0 / 30)
            if let p = r.engine.holdProgress { XCTAssertEqual(p.pose, .fist); seen.append(p.fraction) }
        }
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertLessThan(seen[0], 1)
        XCTAssertEqual(r.events, [.fist])
        XCTAssertNil(r.engine.holdProgress, "ring ends the moment it fires")
    }
}

final class CustomGestureCatalogTests: XCTestCase {
    func testCustomKindsRoundTripAndKeyTheMapping() throws {
        let k = GestureKind.custom("abc123")
        XCTAssertEqual(GestureKind(rawValue: k.rawValue), k)
        XCTAssertEqual(GestureKind.kind(for: GestureEvent.custom("abc123")), k)
        XCTAssertEqual(GestureKind.kind(for: .held(.custom("abc123"), since: 0, dt: 0.02)), k)
        XCTAssertEqual(k.pose, .custom("abc123"))
        XCTAssertNil(GestureKind(rawValue: "custom."))
        XCTAssertEqual(GestureKind.allCases.count, 8, "custom ones are not built-ins")

        var m = GestureMapping.defaults
        XCTAssertEqual(m[k], .none)
        m[k] = .playPause
        let back = GestureMapping.decoded(m.encoded())
        XCTAssertEqual(back[k], .playPause)
        XCTAssertEqual(back[.fist], GestureMapping.defaults[.fist])
        m.remove(k)
        XCTAssertEqual(m[k], .none)

        let c = CustomGesture(name: "Rock", emoji: "🤘")
        XCTAssertEqual(GestureCatalog.info(c.kind, custom: [c]).name, "Rock")
        XCTAssertEqual(GestureCatalog.all(custom: [c]).count, 9)
        var mm = GestureMapping.defaults; mm[c.kind] = .mute
        XCTAssertEqual(GestureCatalog.active(mm, custom: [c]).last?.kind, c.kind)
        XCTAssertEqual(try JSONDecoder().decode(CustomGesture.self, from: JSONEncoder().encode(c)), c)
    }
}
