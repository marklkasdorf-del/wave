import SwiftUI
import AVFoundation
import WaveCore

enum CameraAuth { case notDetermined, authorized, denied }
enum CameraStatus { case idle, running, noCamera }

/// All user-visible state + persisted settings. UI observes this.
@MainActor
final class AppState: ObservableObject {
    private let defaults = UserDefaults.standard

    // Runtime
    @Published var cameraAuth: CameraAuth = .notDetermined
    @Published var cameraStatus: CameraStatus = .idle
    @Published var accessibilityTrusted = false
    @Published var systemSuspended = false          // asleep / locked / screens off
    @Published var previewVisible = false
    @Published var practiceActive = false           // Practice open: nothing is injected
    @Published var practiceDone: Set<GestureKind> = []
    @Published var hotkeyRegistered = true
    @Published var launchAtLoginError: String?
    @Published var showDebug = false                // Settings opened with Option held: reveals "Show timing"
    @Published var recording = false                // Practice "Record" is on
    @Published var recordingSaved: [URL] = []
    @Published var safariAutomation: AutomationStatus = .unknown
    @Published var panicFellBack = false            // last panic couldn't use Safari automation

    // Persisted
    @Published var isOn: Bool { didSet { defaults.set(isOn, forKey: "isOn") } }
    @Published var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboardingDone") } }
    /// Bumped whenever onboarding gains a step people must see (v1.2 added the Safari step => 2).
    /// (v1.4 added "which hand" + "Teach Wave" => 3.)
    static let currentOnboardingVersion = 3
    @Published var onboardingVersion: Int { didSet { defaults.set(onboardingVersion, forKey: "onboardingVersion") } }
    /// Last time we saw Safari control allowed (we can only ask macOS while Safari is running).
    @Published var safariAllowedBefore: Bool { didSet { defaults.set(safariAllowedBefore, forKey: "safariAllowedBefore") } }
    @Published var sensitivity: Double { didSet { defaults.set(sensitivity, forKey: "sensitivity") } }
    @Published var mapping: GestureMapping { didSet { defaults.set(mapping.encoded(), forKey: "gestureMapping") } }
    @Published var reverseScroll: Bool { didSet { defaults.set(reverseScroll, forKey: "reverseScroll") } }
    @Published var showTiming: Bool { didSet { defaults.set(showTiming, forKey: "showTiming") } }
    @Published var showHUD: Bool { didSet { defaults.set(showHUD, forKey: "showHUD") } }
    /// Which hand Wave watches (Vision chirality). The other hand is ignored.
    @Published var dominantHand: WaveCore.Chirality { didSet { defaults.set(dominantHand == .left ? "left" : "right", forKey: "dominantHand") } }
    /// Escape hatch if Vision's left/right labels turn out reversed on this camera.
    @Published var swapHands: Bool { didSet { defaults.set(swapHands, forKey: "swapHands") } }
    @Published var showBubble: Bool { didSet { defaults.set(showBubble, forKey: "showBubble") } }
    @Published var sounds: Bool { didSet { defaults.set(sounds, forKey: "sounds") } }
    @Published var customGestures: [CustomGesture] {
        didSet { defaults.set(try? JSONEncoder().encode(customGestures), forKey: "customGestures") }
    }
    /// The personal pose model (nil = never taught: rules only). Saved by the controller to `modelURL`.
    @Published var poseModel: PoseModel?
    @Published var teachActive = false              // a Teach Wave session is capturing

    static var modelURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wave/model.json")
    }

    init() {
        defaults.register(defaults: [
            "isOn": true, "onboardingDone": false, "sensitivity": 0.8,
            "showHUD": true, "showBubble": true, "sounds": true,
        ])
        isOn = defaults.bool(forKey: "isOn")
        onboardingDone = defaults.bool(forKey: "onboardingDone")
        onboardingVersion = defaults.integer(forKey: "onboardingVersion")
        safariAllowedBefore = defaults.bool(forKey: "safariAllowedBefore")
        // 1.2.2 retuned the engine: older saved sensitivities (0.5 default) were the picky end. Reset once.
        if defaults.integer(forKey: "tuningVersion") < 2 {
            defaults.set(0.8, forKey: "sensitivity"); defaults.set(2, forKey: "tuningVersion")
        }
        // 1.3.0: poses only, new default mapping. Reset once.
        if defaults.integer(forKey: "tuningVersion") < 3 {
            defaults.removeObject(forKey: "gestureMapping"); defaults.set(3, forKey: "tuningVersion")
        }
        sensitivity = defaults.double(forKey: "sensitivity")
        showHUD = defaults.bool(forKey: "showHUD")
        showTiming = defaults.bool(forKey: "showTiming")
        reverseScroll = defaults.bool(forKey: "reverseScroll")
        mapping = GestureMapping.decoded(defaults.data(forKey: "gestureMapping"))
        dominantHand = defaults.string(forKey: "dominantHand") == "left" ? .left : .right
        swapHands = defaults.bool(forKey: "swapHands")
        showBubble = defaults.bool(forKey: "showBubble")
        sounds = defaults.bool(forKey: "sounds")
        customGestures = defaults.data(forKey: "customGestures")
            .flatMap { try? JSONDecoder().decode([CustomGesture].self, from: $0) } ?? []
        poseModel = PoseModel.load(Self.modelURL)
        refreshCameraAuth()
        accessibilityTrusted = AXIsProcessTrusted()
        // install.sh can pre-set the panic website ("panicURL"); apply it once, then forget the key.
        if let url = defaults.string(forKey: "panicURL"), !url.trimmingCharacters(in: .whitespaces).isEmpty {
            mapping[.openPalm] = .openWebsite(url: url, fullScreenSafari: true)
            defaults.set(mapping.encoded(), forKey: "gestureMapping")
        }
        defaults.removeObject(forKey: "panicURL")
    }

    /// Built-in gestures, then the user's own.
    var allKinds: [GestureKind] { GestureKind.builtIns + customGestures.map(\.kind) }
    var allInfo: [GestureInfo] { GestureCatalog.all(custom: customGestures) }
    func info(_ k: GestureKind) -> GestureInfo { GestureCatalog.info(k, custom: customGestures) }

    /// Display name for a pose (custom gestures use the name the user gave them).
    func poseName(_ p: Pose) -> String {
        if case .custom = p { return info(GestureKind.kind(for: p)).name }
        return p.label
    }

    /// The pose a gesture has been taught (needs samples in the model).
    func isTaught(_ k: GestureKind) -> Bool { poseModel?.has(k.modelLabel) ?? false }

    var gestureConfig: GestureConfig {
        var c = GestureConfig()
        c.sensitivity = sensitivity
        c.oneFingerEnabled = mapping.isActive(.point)
        c.peaceEnabled = mapping.isActive(.peace)
        c.fistEnabled = mapping.isActive(.fist)
        c.thumbUpEnabled = mapping.isActive(.thumbUp)
        c.thumbDownEnabled = mapping.isActive(.thumbDown)
        c.threeEnabled = mapping.isActive(.three)
        c.callMeEnabled = mapping.isActive(.callMe)
        c.openPalmEnabled = mapping.isActive(.openPalm)
        c.heldPoses = Set(allKinds.filter { mapping[$0].isHeldScroll }.map(\.pose))
        c.dominantHand = dominantHand
        c.model = poseModel
        c.customEnabled = Set(customGestures.filter { mapping.isActive($0.kind) }.map(\.id))
        return c
    }

    func refreshCameraAuth() {
        let new: CameraAuth
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: new = .authorized
        case .notDetermined: new = .notDetermined
        default: new = .denied
        }
        if new != cameraAuth { cameraAuth = new }
    }

    /// What (if anything) is stopping Wave from working. Drives the warning cards.
    enum Problem { case cameraDenied, cameraNotAsked, noCamera, needsAccessibility, safariBlocked }
    var problems: [Problem] {
        var p: [Problem] = []
        if cameraAuth == .denied { p.append(.cameraDenied) }
        else if cameraAuth == .notDetermined { p.append(.cameraNotAsked) }
        else if cameraStatus == .noCamera { p.append(.noCamera) }
        if !accessibilityTrusted { p.append(.needsAccessibility) }
        if safariAutomation == .denied, usesSafari { p.append(.safariBlocked) }
        return p
    }

    /// Is any gesture set to open a website in Safari?
    var usesSafari: Bool {
        allKinds.contains { if case .openWebsite = mapping[$0] { return true }; return false }
    }

    /// The first onboarding step that still needs doing (0 = just the welcome), or nil if all is well.
    var onboardingStartStep: Int? {
        if !onboardingDone { return 0 }
        if cameraAuth != .authorized { return 1 }
        if !accessibilityTrusted { return 2 }
        if usesSafari, safariAutomation != .allowed, !(safariAutomation == .unknown && safariAllowedBefore) { return 3 }
        if onboardingVersion < Self.currentOnboardingVersion { return 4 }   // permissions are fine: show the new steps
        return nil
    }

    var statusText: String {
        if !isOn { return "Off — turn on, or press \(Brand.hotkeyGlyphs)" }
        if cameraAuth == .denied { return "Camera is blocked" }
        if cameraAuth == .notDetermined { return "Needs camera access" }
        if systemSuspended { return "Paused while your Mac sleeps or is locked" }
        if cameraStatus == .noCamera { return "No camera found" }
        if !accessibilityTrusted { return "Needs permission to press keys" }
        return "Ready — just show your hand"
    }

    enum Light { case off, ok, warn }
    var light: Light {
        if !isOn { return .off }
        if !problems.isEmpty { return .warn }
        return .ok
    }
}

/// Live hand data for the camera preview + practice skeleton. Only updated while something is
/// actually showing it.
@MainActor
final class PreviewModel: ObservableObject {
    @Published var points: [Point2]?       // view space (mirrored, top-left origin)
    @Published var pose: Pose = .none
    @Published var aspect: Double = 4.0 / 3.0
    /// How the latest frame was decided: the personal model ("learned") or the built-in rules.
    @Published var source: GestureEngine.Source = .rules
    @Published var confidence: Double?
    /// The last pose that was actually recognised (Practice "Wrong? Teach it").
    @Published var lastPose: Pose = .none
    func clear() { points = nil; pose = .none; confidence = nil }
}
