import AVFoundation
import Vision
import WaveCore

struct TrackerFrame: Sendable {
    var viewPoints: [Point2]?
    var pose: Pose
    var aspect: Double
    var source: GestureEngine.Source = .rules
    var confidence: Double?
}

/// The pose being held toward its action, 0...1 (drives the HUD bubble's ring).
struct HoldReport: Sendable, Equatable {
    var pose: Pose
    var fraction: Double
}

/// Camera + Vision -> landmark frames -> GestureEngine. All mutable state lives on `queue`.
final class HandTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    nonisolated(unsafe) let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "wave.tracker", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var configured = false
    private var engine = GestureEngine()
    private var lastProcessed: TimeInterval = 0
    private var lastHandSeen: TimeInterval?
    private var wantsFrames = false
    private var recorder: FrameRecorder?
    private let sequence = VNSequenceRequestHandler()

    /// Called ON THE TRACKER QUEUE (no main-thread hop) with the frame's capture time on the host
    /// clock, so injection happens immediately and latency can be measured.
    var onEvents: (@Sendable ([GestureEvent], _ captureTime: TimeInterval) -> Void)?
    /// The pose being held toward its action (rounded to 1/20; changes only), nil when none is filling.
    var onHold: (@Sendable (HoldReport?) -> Void)?
    private var lastHold: HoldReport?
    /// The chosen hand's landmarks, every frame (nil = no usable hand). Only while Teach Wave is capturing.
    var onLandmarks: (@Sendable (LandmarkFrame?) -> Void)?
    private var wantsLandmarks = false
    /// Vision's left/right labels reversed (escape hatch, Settings).
    private var swapHands = false
    var onFrame: (@Sendable (TrackerFrame) -> Void)?
    var onStatus: (@Sendable (CameraStatus) -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                               object: session, queue: nil) { [weak self] _ in
            self?.onStatus?(.noCamera)
        }
    }

    func setConfig(_ c: GestureConfig) { queue.async { self.engine.config = c } }
    func setWantsFrames(_ w: Bool) { queue.async { self.wantsFrames = w } }
    func setWantsLandmarks(_ w: Bool) { queue.async { self.wantsLandmarks = w } }
    func setSwapHands(_ s: Bool) { queue.async { self.swapHands = s } }
    func resetEngine() { queue.async { self.engine.reset() } }
    func setRecorder(_ r: FrameRecorder?) { queue.async { self.recorder = r } }

    func start() {
        queue.async {
            guard self.configure() else { self.onStatus?(.noCamera); return }
            if !self.session.isRunning {
                self.engine.reset()
                self.lastHandSeen = nil
                self.session.startRunning()
            }
            self.onStatus?(self.session.isRunning ? .running : .noCamera)
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.engine.reset()
            self.onStatus?(.idle)
        }
    }

    private func configure() -> Bool {
        if configured { return true }
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(for: .video)
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)
        // Never queue frames: if we are busy the camera drops the late one. A backlog = growing lag.
        output.alwaysDiscardsLateVideoFrames = true
        // Native camera format (no BGRA conversion); Vision takes it directly.
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        Self.preferFastFormat(device, session: session)
        configured = true
        return true
    }

    /// 640x480 at 60 fps if the camera offers it, else 30 fps. Best effort; any failure keeps the preset.
    private static func preferFastFormat(_ device: AVCaptureDevice, session: AVCaptureSession) {
        let fast = device.formats.first { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width == 640 && d.height == 480 && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 59 }
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if let fast {
                device.activeFormat = fast
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
            } else if let r = device.activeFormat.videoSupportedFrameRateRanges.first, r.maxFrameRate >= 30 {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            }
        } catch {}
    }

    // MARK: Frames

    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2   // two hands: we act on the chosen one (the other may be on the trackpad)
        return r
    }()

    private static let jointOrder: [VNHumanHandPoseObservation.JointName] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        // Responsiveness beats battery: full rate always, except after 30 s with nobody in view,
        // when we idle at ~15 fps. The first frame with a hand brings full rate back instantly.
        if lastHandSeen == nil { lastHandSeen = t }
        let idle = t - (lastHandSeen ?? t) > 30
        if idle, t - lastProcessed < 1.0 / 15 * 0.9 { return }
        lastProcessed = t

        guard let px = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let aspect = Double(CVPixelBufferGetWidth(px)) / Double(max(1, CVPixelBufferGetHeight(px)))

        var events: [GestureEvent] = []
        var chosen: LandmarkFrame?
        do {
            try sequence.perform([request], on: px, orientation: .up)
            let swap = swapHands
            let frames = (request.results ?? []).compactMap { Self.frame(from: $0, time: t, aspect: aspect, swap: swap) }
            // Only the chosen hand counts (unknown chirality is accepted); of those, the closest one.
            let want = engine.config.dominantHand
            let usable = frames.filter { want == nil || $0.chirality == nil || $0.chirality == want }
            chosen = usable.max(by: { Self.size($0) < Self.size($1) })
        } catch {}

        if let frame = chosen {
            lastHandSeen = t
            events = engine.process(frame)
        } else {
            events = engine.processNoHand(at: t)
        }
        let hold = engine.holdProgress.map { HoldReport(pose: $0.pose, fraction: (($0.fraction * 20).rounded() / 20)) }
        if hold != lastHold { lastHold = hold; onHold?(hold) }
        // Inject straight from this queue; UI work happens afterwards on the main thread.
        if !events.isEmpty { onEvents?(events, t) }
        recorder?.add(LandmarkRecording.frame(from: chosen, time: t, aspect: aspect))
        if wantsLandmarks { onLandmarks?(chosen) }
        if wantsFrames {
            onFrame?(TrackerFrame(viewPoints: chosen?.viewPoints, pose: engine.stablePose, aspect: aspect,
                                  source: engine.lastCall?.source ?? .rules, confidence: engine.lastCall?.confidence))
        }
    }

    private static func size(_ f: LandmarkFrame) -> Double {
        GestureEngine.assess(f).size
    }

    /// Vision points: normalized, origin BOTTOM-LEFT, unmirrored. Passed through untouched;
    /// WaveCore does the mirroring/flipping in one place.
    ///
    /// CHIRALITY: Vision reports the hand's anatomy as it appears in the (unmirrored) image, so the
    /// user's own right hand is `.right` even though the on-screen preview is mirrored. `swap` undoes
    /// that assumption if a camera turns out to deliver it the other way round.
    private static func frame(from obs: VNHumanHandPoseObservation, time: TimeInterval, aspect: Double,
                              swap: Bool) -> LandmarkFrame? {
        guard let all = try? obs.recognizedPoints(.all) else { return nil }
        var pts: [Point2] = []
        var conf: [Float] = []
        for name in jointOrder {
            if let p = all[name] {
                pts.append(Point2(Double(p.location.x), Double(p.location.y)))
                conf.append(p.confidence)
            } else {
                pts.append(Point2(0, 0)); conf.append(0)
            }
        }
        var side: WaveCore.Chirality? = obs.chirality == .left ? .left : (obs.chirality == .right ? .right : nil)
        if swap { side = side?.opposite }
        return LandmarkFrame(time: time, points: pts, confidences: conf, aspect: aspect, chirality: side)
    }
}
