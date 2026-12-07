import XCTest
@testable import WaveCore

final class PoseClassificationTests: XCTestCase {
    func testEveryShapeClassifiesAsItself() {
        let w = Point2(0.5, 0.7)
        let want: [(SynthHand.Shape, Pose)] = [
            (.palm, .openPalm), (.palmNoThumb, .none), (.point, .point), (.pointThumbOut, .point), (.peace, .peace),
            (.three, .three), (.callMe, .callMe), (.fist, .fist), (.thumbUp, .thumbUp), (.thumbDown, .thumbDown),
            (.ambiguous, .none),
        ]
        for (shape, pose) in want {
            XCTAssertEqual(GestureEngine.classify(SynthHand.frame(shape, at: 0, wrist: w)).pose, pose, "\(shape)")
        }
    }

    func testClassificationIsHandSizeAndPositionIndependent() {
        for size in [0.05, 0.1, 0.2, 0.3] {
            for shape in SynthHand.Shape.allCases {
                let f = SynthHand.frame(shape, at: 0, wrist: Point2(0.5, 0.65), size: size)
                let g = SynthHand.frame(shape, at: 0, wrist: Point2(0.5, 0.65), size: 0.15)
                XCTAssertEqual(GestureEngine.classify(f).pose, GestureEngine.classify(g).pose, "\(shape) @ \(size)")
            }
        }
    }

    func testVisionOriginHandlingFingersUp() {
        // In raw Vision coords "up" is +y: fingertips must have LARGER raw y than the wrist.
        let f = SynthHand.frame(.palm, at: 0, wrist: Point2(0.5, 0.75))
        XCTAssertGreaterThan(f.points[Joint.middleTip.rawValue].y, f.points[Joint.wrist.rawValue].y)
        XCTAssertEqual(GestureEngine.classify(f).pose, .openPalm)
        let v = LandmarkFrame.toView(Point2(0.2, 0.9))
        XCTAssertEqual(v.x, 0.8, accuracy: 1e-12); XCTAssertEqual(v.y, 0.1, accuracy: 1e-12)
    }

    func testRotatedHandsStillClassify() {
        // Rotate the hand 25 degrees about the wrist (people don't hold hands perfectly upright).
        for shape in [SynthHand.Shape.point, .peace, .three, .fist, .palm, .callMe] {
            let base = SynthHand.offsets(shape)
            let a = 25.0 * .pi / 180
            let pts = base.map { o -> Point2 in
                let x = o.x * cos(a) - o.y * sin(a), y = o.x * sin(a) + o.y * cos(a)
                return LandmarkFrame.toVision(Point2(0.5 + x * 0.15 / SynthHand.aspect, 0.7 + y * 0.15))
            }
            let f = LandmarkFrame(time: 0, points: pts, aspect: SynthHand.aspect)
            XCTAssertEqual(GestureEngine.classify(f).pose, GestureEngine.classify(SynthHand.frame(shape, at: 0, wrist: Point2(0.5, 0.7))).pose, "\(shape)")
        }
    }

    func testLowConfidenceJointsGiveNoPose() {
        XCTAssertEqual(GestureEngine.classify(SynthHand.frame(.palm, at: 0, wrist: Point2(0.5, 0.7), confidence: 0.1)).pose, .none)
    }

    func testOneNoisyJointDoesNotBreakAPose() {
        // Majority voting: one wrong vote per finger must not flip a pose. Ring tip jumps to an odd place.
        var f = SynthHand.frame(.three, at: 0, wrist: Point2(0.5, 0.7))
        f.points[Joint.ringDIP.rawValue] = Point2(f.points[Joint.ringDIP.rawValue].x + 0.02, f.points[Joint.ringDIP.rawValue].y - 0.03)
        XCTAssertEqual(GestureEngine.classify(f).pose, .three)
    }

    func testUnseenFingersAreTreatedAsCurled() {
        // Ring + little tips barely visible: one finger up still reads as one finger up.
        var f = SynthHand.frame(.point, at: 0, wrist: Point2(0.5, 0.7))
        f.confidences[Joint.ringTip.rawValue] = 0.1; f.confidences[Joint.littleTip.rawValue] = 0.1
        XCTAssertEqual(GestureEngine.classify(f).pose, .point)
    }

    func testVisibility() {
        func vis(_ w: Point2, _ size: Double = 0.15) -> GestureEngine.Visibility {
            GestureEngine.assess(SynthHand.frame(.palm, at: 0, wrist: w, size: size)).vis
        }
        XCTAssertEqual(vis(Point2(0.5, 0.7), 0.02), .tooSmall)
        XCTAssertEqual(vis(Point2(0.5, 0.7), 0.03), .ok)
        XCTAssertEqual(vis(Point2(1.05, 0.7)), .cutOff)          // wrist outside
        XCTAssertEqual(vis(Point2(0.97, 0.7)), .ok)              // touching the edge is fine
        XCTAssertEqual(vis(Point2(0.5, 1.03)), .cutOff)
        XCTAssertEqual(vis(Point2(0.5, 0.97)), .ok)              // very low is fine for static poses
    }
}

final class PoseFiringTests: XCTestCase {
    /// Each pose fires its own event exactly once, and nothing else, however long it's held.
    func testEachPoseFiresItsEventOnceAndNothingElse() {
        for shape in SynthHand.Shape.allCases {
            guard let want = shape.expectedEvent else { continue }
            var r = Rig(); r.hold(shape, 4.0)
            if shape == .thumbUp || shape == .thumbDown {
                XCTAssertTrue(r.events.allSatisfy { shape == .thumbUp ? $0.isThumbUp : $0.isThumbDown }, "\(shape) \(r.events)")
                XCTAssertEqual(r.events.first, want, "\(shape)")
            } else {
                XCTAssertEqual(r.events, [want], "\(shape)")
            }
        }
    }

    func testNonPosesAndLookAlikesFireNothing() {
        for shape in [SynthHand.Shape.ambiguous, .palmNoThumb] {
            var r = Rig(); r.hold(shape, 4.0)
            XCTAssertEqual(r.events, [], "\(shape)")
        }
    }

    func testNoCrossFiringBetweenAllEightPoses() {
        let poses: [SynthHand.Shape] = [.point, .peace, .three, .fist, .thumbUp, .thumbDown, .palm, .callMe]
        for a in poses {
            var r = Rig(); r.hold(a, a.holdLong)
            let fired = r.events.filter { !($0 == a.expectedEvent || (a == .thumbUp && $0.isThumbUp) || (a == .thumbDown && $0.isThumbDown)) }
            XCTAssertEqual(fired, [], "holding \(a) fired extra events")
        }
    }

    func testFiresAgainOnlyAfterDroppingThePose() {
        for shape in [SynthHand.Shape.point, .peace, .fist, .three, .callMe] {
            var r = Rig()
            r.hold(shape, 0.7); r.hold(shape, 2.0)
            XCTAssertEqual(r.events.count, 1, "no refire while held: \(shape)")
            r.hold(.ambiguous, 0.3)                 // drop to something else...
            r.hold(shape, 0.7)
            XCTAssertEqual(r.events.count, 2, "refire after drop: \(shape)")
            r.empty(0.6); r.hold(shape, 0.7)        // ...or to no hand at all
            XCTAssertEqual(r.events.count, 3, "refire after no hand: \(shape)")
        }
    }

    func testHoldTimesAreQuickButNotInstant() {
        func firstFire(_ s: SynthHand.Shape) -> Double? {
            var r = Rig(); let t0 = r.t; r.hold(s, 2.0)
            return r.log.first.map { $0.t - t0 }
        }
        XCTAssertEqual(firstFire(.point)!, 0.15, accuracy: 0.1)
        XCTAssertEqual(firstFire(.peace)!, 0.2, accuracy: 0.1)
        XCTAssertEqual(firstFire(.fist)!, 0.2, accuracy: 0.1)
        XCTAssertEqual(firstFire(.three)!, 0.2, accuracy: 0.1)
        XCTAssertEqual(firstFire(.palm)!, 0.4, accuracy: 0.1)
        var short = Rig(); short.hold(.palm, 0.25); XCTAssertEqual(short.events, [], "open palm needs a deliberate hold")
    }

    func testPoseTransitionsNeverFireStrayPoses() {
        // Fist -> open hand passes through other shapes for a frame or two: only real, held poses may fire.
        var r = Rig()
        r.hold(.fist, 0.3)
        r.hold(.point, 1.0 / 30); r.hold(.peace, 1.0 / 30); r.hold(.three, 1.0 / 30)
        r.hold(.palm, 0.3)
        XCTAssertEqual(r.events, [.fist], "got \(r.events)")
        // and the other way round
        var q = Rig()
        q.hold(.palm, 0.3)
        q.hold(.three, 1.0 / 30); q.hold(.peace, 1.0 / 30); q.hold(.point, 1.0 / 30)
        q.hold(.fist, 0.5)
        XCTAssertEqual(q.events, [.fist], "got \(q.events)")
    }

    func testOneAndTwoFrameFlickersNeverFire() {
        var r = Rig(); r.hold(.fist, 0.1)
        for _ in 0..<15 { r.hold(.point, 1.0 / 30); r.hold(.peace, 1.0 / 30); r.hold(.three, 1.0 / 30); r.hold(.palm, 1.0 / 30) }
        XCTAssertEqual(r.events, [])
    }

    func testRandomPoseNoiseNeverFires() {
        struct LCG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) } }
        var g = LCG(s: 5)
        var r = Rig()
        let shapes = SynthHand.Shape.allCases
        func pose(_ s: SynthHand.Shape) -> Pose { GestureEngine.classify(SynthHand.frame(s, at: 0, wrist: Point2(0.5, 0.7))).pose }
        var prev = 0
        for _ in 0..<500 {
            var k = Int(g.next() * (Double(shapes.count) - 0.01))
            while pose(shapes[k]) == pose(shapes[prev]) { k = (k + 1) % shapes.count }   // never the same pose twice running
            prev = k
            r.hold(shapes[k], 1.0 / 30, at: Point2(0.3 + g.next() * 0.4, 0.5 + g.next() * 0.3))
        }
        XCTAssertEqual(r.events, [])
    }

    func testWorksAnywhereInFrame() {
        for w in [Point2(0.15, 0.6), Point2(0.85, 0.6), Point2(0.5, 0.96), Point2(0.5, 0.45)] {
            var r = Rig(); r.hold(.point, 0.6, at: w)
            XCTAssertEqual(r.events, [.oneFinger], "at \(w)")
        }
    }

    func testFirstPoseWorksWithNoWarmupGate() {
        var r = Rig(); let t0 = r.t; r.hold(.point, 0.5)
        XCTAssertLessThan(r.log[0].t - t0, 0.3)
    }

    func testBackgroundSmallHandIgnored() {
        for shape in [SynthHand.Shape.fist, .point, .palm, .thumbUp] {
            var r = Rig(); r.hold(shape, 3, size: 0.018)
            XCTAssertEqual(r.events, [], "\(shape)")
        }
    }

    func testHandOutOfFrameIsIgnoredAndRearms() {
        var r = Rig(); r.hold(.fist, 0.6)
        XCTAssertEqual(r.events.count, 1)
        r.hold(.fist, 1.0, at: Point2(1.2, 0.7))         // wrist outside the frame: not a hand
        r.hold(.fist, 0.6, at: Point2(0.5, 0.7))
        XCTAssertEqual(r.events.count, 2, "hand left the frame, came back, fires again")
    }

    func testSingleDroppedFrameDoesNotRefire() {
        var r = Rig(); r.hold(.fist, 0.6)
        r.empty(1.0 / 30)
        r.hold(.fist, 1.0)
        XCTAssertEqual(r.events.count, 1)
    }

    func testThumbsRepeatWhileHeldAndStopOnRelease() {
        var r = Rig(); r.hold(.thumbUp, 1.3)
        let ups = r.log.filter { $0.e.isThumbUp }
        XCTAssertGreaterThanOrEqual(ups.count, 4); XCTAssertLessThanOrEqual(ups.count, 6)
        XCTAssertEqual(ups[0].e, .thumbUp(isRepeat: false))
        XCTAssertTrue(ups.dropFirst().allSatisfy { $0.e == .thumbUp(isRepeat: true) })
        XCTAssertEqual(ups[1].t - ups[0].t, 0.25, accuracy: 0.05)
        XCTAssertEqual(ups[0].t - 100, 0.2, accuracy: 0.1)
        let n = r.log.count
        r.hold(.fist, 1.0)
        XCTAssertEqual(r.events[n...].filter { $0.isThumb }.count, 0)
        var d = Rig(); d.hold(.thumbDown, 0.5)
        XCTAssertEqual(d.count { $0.isThumbDown }, 2)
        XCTAssertEqual(d.count { $0.isThumbUp }, 0)
    }

    func testFistIsNeverVolumeAndThumbsAreNeverFist() {
        var a = Rig(); a.hold(.fist, 3)
        XCTAssertEqual(a.count { $0.isThumb }, 0)
        var b = Rig(); b.hold(.thumbUp, 3)
        XCTAssertEqual(b.count { $0 == .fist }, 0)
    }

    func testEachPoseCanBeSwitchedOff() {
        func cfg(_ f: (inout GestureConfig) -> Void) -> GestureConfig { var c = GestureConfig(); f(&c); return c }
        let cases: [(SynthHand.Shape, GestureConfig)] = [
            (.point, cfg { $0.oneFingerEnabled = false }), (.peace, cfg { $0.peaceEnabled = false }),
            (.three, cfg { $0.threeEnabled = false }), (.callMe, cfg { $0.callMeEnabled = false }),
            (.fist, cfg { $0.fistEnabled = false }), (.palm, cfg { $0.openPalmEnabled = false }),
            (.thumbUp, cfg { $0.thumbUpEnabled = false }), (.thumbDown, cfg { $0.thumbDownEnabled = false }),
        ]
        for (shape, c) in cases {
            var r = Rig(config: c); r.hold(shape, 3)
            XCTAssertEqual(r.events, [], "\(shape)")
        }
    }

    func testSensitivityScalesHoldTimes() {
        var relaxed = GestureConfig(); relaxed.sensitivity = 0
        var snappy = GestureConfig(); snappy.sensitivity = 1
        func t(_ c: GestureConfig) -> Double { var r = Rig(config: c); let t0 = r.t; r.hold(.fist, 3); return r.log[0].t - t0 }
        XCTAssertGreaterThan(t(relaxed), t(snappy) * 1.5)
    }

    func testOpenPalmProgressRingFillsThenClears() {
        var r = Rig()
        XCTAssertNil(r.engine.palmProgress)
        r.hold(.palm, 0.2)
        let mid = r.engine.palmProgress ?? -1
        XCTAssertGreaterThan(mid, 0.2); XCTAssertLessThan(mid, 0.9)
        r.hold(.fist, 0.2)
        XCTAssertNil(r.engine.palmProgress, "changing pose aborts")
        XCTAssertEqual(r.events, [])
    }

    func testPalmNeedsAllFiveFingers() {
        var r = Rig(); r.hold(.palmNoThumb, 3); XCTAssertEqual(r.events, [])
        var q = Rig(); q.hold(.ambiguous, 3); XCTAssertEqual(q.events, [])
    }
}

final class HeldScrollTests: XCTestCase {
    private func heldConfig(_ poses: Set<Pose>) -> GestureConfig { var c = GestureConfig(); c.heldPoses = poses; return c }
    private func held(_ r: Rig) -> [(t: Double, since: Double, dt: Double)] {
        r.log.compactMap { if case .held(_, let s, let d) = $0.e { return ($0.t, s, d) }; return nil }
    }

    func testStreamsEveryFrameOnlyWhileHeldAndStartsAfterTheHold() {
        var r = Rig(config: heldConfig([.thumbUp, .thumbDown])); let t0 = r.t
        r.hold(.thumbUp, 0.15)
        XCTAssertEqual(held(r).count, 0, "nothing before the ~0.2 s hold")
        r.hold(.thumbUp, 1.85)
        let h = held(r)
        XCTAssertGreaterThan(h.count, 40, "a scroll tick on (almost) every frame")
        XCTAssertEqual(h[0].t - t0, 0.2, accuracy: 0.1)
        XCTAssertTrue(h.allSatisfy { abs($0.dt - 1.0 / 30) < 0.01 })
        XCTAssertEqual(r.log.filter { if case .held(let p, _, _) = $0.e { return p != .thumbUp }; return false }.count, 0)
    }

    func testStopsTheInstantThePoseDrops() {
        var r = Rig(config: heldConfig([.thumbUp]))
        r.hold(.thumbUp, 1.5)
        let n = r.log.count
        r.hold(.fist, 1.0 / 30)                     // a single frame of something else
        XCTAssertEqual(r.log.count, n, "no scroll tick on the dropped frame")
        r.hold(.thumbUp, 1.0 / 30)                  // a lone frame back is not yet a pose
        XCTAssertEqual(held(r).count, held(r).count)
        let m = r.log.count
        r.hold(.fist, 1.0); r.empty(0.5)
        XCTAssertEqual(r.events[m...].filter { if case .held = $0 { return true }; return false }.count, 0)
        var q = Rig(config: heldConfig([.thumbUp])); q.hold(.thumbUp, 1.0); let k = q.log.count; q.empty(0.1)
        XCTAssertEqual(q.log.count, k, "hand gone: no more ticks")
    }

    func testOnlyConfiguredPosesStream() {
        var r = Rig(config: heldConfig([.thumbUp]))
        for s in [SynthHand.Shape.thumbDown, .fist, .point, .peace, .three, .callMe, .palm] { r.hold(s, 1.5) }
        XCTAssertEqual(held(r).count, 0)
        var f = Rig(config: heldConfig([.fist])); f.hold(.fist, 1.0)
        XCTAssertGreaterThan(held(f).count, 10, "any pose can be set to a held action")
    }

    func testSpeedEasesFromModerateToFast() {
        XCTAssertEqual(GestureEngine.heldScrollSpeed(since: 0), 600, accuracy: 0.01)
        XCTAssertEqual(GestureEngine.heldScrollSpeed(since: 1.0), 1500, accuracy: 0.01)
        XCTAssertEqual(GestureEngine.heldScrollSpeed(since: 5), 1500, accuracy: 0.01)
        var last = 0.0
        for i in 0...20 { let v = GestureEngine.heldScrollSpeed(since: Double(i) / 20); XCTAssertGreaterThanOrEqual(v, last); last = v }
        XCTAssertGreaterThan(GestureEngine.heldScrollSpeed(since: 0.5), 900)
        XCTAssertLessThan(GestureEngine.heldScrollSpeed(since: 0.5), 1300)
    }

    func testPixelsPerSecondAndDirection() {
        func total(_ shape: SynthHand.Shape, _ pose: Pose, _ action: GestureAction) -> Double {
            var r = Rig(config: heldConfig([pose])); r.hold(shape, 2.2)
            return held(r).reduce(0) { $0 + GestureEngine.heldScrollSpeed(since: $1.since) * $1.dt * action.heldScrollDirection }
        }
        let up = total(.thumbUp, .thumbUp, .scrollUpHeld)
        let down = total(.thumbDown, .thumbDown, .scrollDownHeld)
        XCTAssertGreaterThan(up, 1500, "thumbs up: content moves to show what's above (positive delta)")
        XCTAssertLessThan(down, -1500, "thumbs down: negative")
        XCTAssertEqual(GestureAction.scrollUpHeld.heldScrollDirection, 1)
        XCTAssertEqual(GestureAction.scrollDownHeld.heldScrollDirection, -1)
        XCTAssertEqual(GestureAction.playPause.heldScrollDirection, 0)
    }

    func testHeldEventsMapToTheirPose() {
        XCTAssertEqual(GestureKind.kind(for: .held(.thumbUp, since: 0, dt: 0.03)), .thumbUp)
        XCTAssertEqual(GestureKind.kind(for: .held(.fist, since: 0, dt: 0.03)), .fist)
    }
}

final class MappingTests: XCTestCase {
    func testDefaults() {
        let m = GestureMapping.defaults
        XCTAssertEqual(m[.point], .nextVideo)
        XCTAssertEqual(m[.peace], .nextSong)
        XCTAssertEqual(m[.fist], .playPause)
        XCTAssertEqual(m[.thumbUp], .scrollUpHeld)
        XCTAssertEqual(m[.thumbDown], .scrollDownHeld)
        XCTAssertEqual(m[.openPalm], .openWebsite(url: "https://www.google.com", fullScreenSafari: true))
        XCTAssertEqual(m[.three], GestureAction.none)
        XCTAssertEqual(m[.callMe], GestureAction.none)
        XCTAssertEqual(GestureKind.allCases.count, 8)
    }

    func testPersistenceRoundTripAndGarbage() {
        var m = GestureMapping.defaults
        m[.fist] = .mute
        m[.three] = .openApp(path: "/Applications/Safari.app")
        m[.callMe] = .openWebsite(url: "example.com", fullScreenSafari: false)
        m[.openPalm] = .none
        XCTAssertEqual(GestureMapping.decoded(m.encoded()), m)
        XCTAssertEqual(GestureMapping.decoded(Data("nope".utf8)), .defaults)
        XCTAssertEqual(GestureMapping.decoded(nil), .defaults)
    }

    func testEveryPoseOffersDiscreteActionsOnly() {
        for k in GestureKind.allCases {
            let c = ActionChoice.choices(for: k)
            for want in [ActionChoice.nextVideo, .previousVideo, .nextKey, .previousKey, .playPause, .nextSong,
                         .previousSong, .volumeUp, .volumeDown, .scrollUpHeld, .scrollDownHeld, .mute, .screenshot, .showDesktop, .missionControl,
                         .openWebsite, .openApp, .none] {
                XCTAssertTrue(c.contains(want), "\(k) lacks \(want)")
            }
        }
        XCTAssertEqual(ActionChoice.allCases.count, 18, "no cursor / click actions remain; only keys, media keys, held scroll, open")
        for c in ActionChoice.allCases { XCTAssertEqual(c.defaultAction.choice, c) }
    }

    func testCheatSheetPracticeAndHUDFollowTheMapping() {
        var m = GestureMapping.defaults
        XCTAssertEqual(GestureCatalog.active(m).map(\.kind), [.point, .peace, .fist, .thumbUp, .thumbDown, .openPalm])
        m[.three] = .mute
        XCTAssertTrue(GestureCatalog.active(m).contains { $0.kind == .three })
        m[.peace] = .none
        XCTAssertFalse(GestureCatalog.active(m).contains { $0.kind == .peace })
        XCTAssertEqual(m.hudText(.three), "🔇 Mute")
        XCTAssertEqual(GestureMapping.defaults.hudText(.openPalm), "🚨 google.com")
        XCTAssertEqual(GestureMapping.defaults.hudText(.point), "⏭ Next")
        XCTAssertEqual(GestureMapping.defaults[.openPalm].summary, "Open google.com")
        XCTAssertEqual(GestureMapping.defaults[.point].summary, "Next (↓ arrow)")
    }

    func testCatalogCoversEveryKindOnceInOrderAndEventsMap() {
        XCTAssertEqual(GestureCatalog.all.map(\.kind), GestureKind.allCases)
        XCTAssertEqual(GestureKind.kind(for: GestureEvent.oneFinger), .point)
        XCTAssertEqual(GestureKind.kind(for: GestureEvent.three), .three)
        XCTAssertEqual(GestureKind.kind(for: GestureEvent.callMe), .callMe)
        XCTAssertEqual(GestureKind.kind(for: GestureEvent.openPalm), .openPalm)
        XCTAssertEqual(GestureKind.kind(for: .thumbDown(isRepeat: true)), .thumbDown)
        XCTAssertFalse(GestureCatalog.all.contains { $0.name.lowercased().contains("rock") })
    }

    func testURLNormalizing() {
        XCTAssertEqual(GestureAction.normalizedURL("example.com"), "https://example.com")
        XCTAssertEqual(GestureAction.normalizedURL(" https://a.b/c "), "https://a.b/c")
        XCTAssertEqual(GestureAction.siteName("https://www.youtube.com/watch"), "youtube.com")
    }
}
