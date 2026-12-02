import SwiftUI
import AVFoundation
import WaveCore

/// One thing Teach Wave asks for: a built-in pose, a custom gesture, or "Rest" (not a gesture).
struct TeachTarget: Identifiable, Equatable {
    var id: String { label }
    let label: String            // the PoseModel class label
    let kind: GestureKind?       // nil = Rest
    let emoji: String
    let name: String
    let hint: String

    static let rest = TeachTarget(label: PoseModel.restLabel, kind: nil, emoji: "😌", name: "Rest",
                                  hint: "Relax your hand. Let it hang, or scratch your head.")

    private static let hints: [GestureKind: String] = [
        .point: "Index finger up, the others curled in.",
        .peace: "Index and middle fingers up.",
        .fist: "All fingers curled into a fist.",
        .thumbUp: "A fist with your thumb pointing up.",
        .thumbDown: "A fist with your thumb pointing down.",
        .three: "Index, middle and ring fingers up.",
        .callMe: "Thumb and pinky out, the rest curled.",
        .openPalm: "All five fingers spread wide.",
    ]

    static func make(_ kind: GestureKind, custom: [CustomGesture]) -> TeachTarget {
        let info = GestureCatalog.info(kind, custom: custom)
        return TeachTarget(label: kind.modelLabel, kind: kind, emoji: info.emoji, name: info.name,
                           hint: hints[kind] ?? "Make your shape clearly, then hold it.")
    }
}

/// Runs one Teach Wave session: for each target a 3-2-1, then ~1.5 s of capture ("move it around a
/// little"). Only frames that pass `assess == .ok` from the chosen hand count; it needs
/// `minGoodFrames` of them, otherwise it says what's wrong and retries itself.
@MainActor
final class TeachModel: ObservableObject {
    enum Phase: Equatable { case ready, countdown(Int), capturing, retry(String), finished }

    static let captureSeconds = 1.5
    static let countdownStep = 0.7
    static let minGoodFrames = 20

    let targets: [TeachTarget]
    let hand: WaveCore.Chirality
    @Published private(set) var index = 0
    @Published private(set) var phase: Phase = .ready
    @Published private(set) var progress = 0.0           // capture ring, 0...1
    @Published private(set) var done: Set<String> = []

    /// Wired by the controller.
    var commit: ((_ label: String, _ features: [[Float]]) -> Void)?
    var saveRecording: ((FrameRecorder) -> Void)?
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?

    private var task: Task<Void, Never>?
    private var feats: [[Float]] = []
    private var recorder: FrameRecorder?
    private var noHand = 0, tooSmall = 0, cutOff = 0

    init(targets: [TeachTarget], hand: WaveCore.Chirality) { self.targets = targets; self.hand = hand }

    var current: TeachTarget? { targets.indices.contains(index) ? targets[index] : nil }
    var isRunning: Bool {
        switch phase { case .countdown, .capturing, .retry: return true; case .ready, .finished: return false }
    }

    func start() {
        guard !isRunning, !targets.isEmpty else { return }
        index = 0; done = []
        onBegin?()
        run()
    }

    /// Give up on the current one and go to the next.
    func skip() {
        guard isRunning else { return }
        index += 1
        run()
    }

    /// Stop everything (window closed, step skipped). Keeps what was already taught.
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        phase = .ready
        onEnd?()
    }

    private func run() {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            while let self, let target = self.current {
                for n in [3, 2, 1] {
                    self.phase = .countdown(n)
                    try? await Task.sleep(for: .seconds(Self.countdownStep))
                    if Task.isCancelled { return }
                }
                self.beginCapture(target)
                let t0 = Date()
                while Date().timeIntervalSince(t0) < Self.captureSeconds {
                    self.progress = min(Date().timeIntervalSince(t0) / Self.captureSeconds, 1)
                    try? await Task.sleep(for: .milliseconds(40))
                    if Task.isCancelled { return }
                }
                if let problem = self.finishCapture(target) {
                    self.phase = .retry(problem)
                    try? await Task.sleep(for: .seconds(1.6))
                } else {
                    self.progress = 1
                    try? await Task.sleep(for: .milliseconds(600))
                    self.index += 1
                }
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.phase = .finished
            self.onEnd?()
        }
    }

    private func beginCapture(_ t: TeachTarget) {
        feats = []; noHand = 0; tooSmall = 0; cutOff = 0
        progress = 0
        recorder = FrameRecorder(gesture: t.kind, sensitivity: 0.8, tag: "teach-" + t.label)
        phase = .capturing
    }

    /// nil = captured and committed; otherwise what to tell the user.
    private func finishCapture(_ t: TeachTarget) -> String? {
        if feats.count >= Self.minGoodFrames {
            commit?(t.label, feats)
            if let r = recorder { saveRecording?(r) }
            recorder = nil
            done.insert(t.label)
            return nil
        }
        recorder = nil
        let worst = max(noHand, tooSmall, cutOff)
        if worst == 0 || worst == noHand { return "I can't see your \(hand == .left ? "left" : "right") hand. Hold it up to the camera." }
        if worst == tooSmall { return "Move your hand a little closer." }
        return "Your hand is cut off. Move back so all of it is in view."
    }

    /// Landmarks of the chosen hand from the tracker (nil = no usable hand this frame).
    func ingest(_ f: LandmarkFrame?) {
        guard phase == .capturing else { return }
        recorder?.add(LandmarkRecording.frame(from: f, time: f?.time ?? 0, aspect: f?.aspect ?? 4.0 / 3.0))
        guard let f else { noHand += 1; return }
        switch GestureEngine.assess(f).vis {
        case .ok:
            if let v = PoseModel.features(f, hand: hand) { feats.append(v) } else { noHand += 1 }
        case .tooSmall: tooSmall += 1
        case .cutOff: cutOff += 1
        }
    }
}

/// The teach card + live camera + progress chips. Used inside onboarding and in the Teach window.
struct TeachFlowView: View {
    @ObservedObject var teach: TeachModel
    @ObservedObject var state: AppState
    @ObservedObject var model: PreviewModel
    let session: AVCaptureSession
    /// Show Start / Skip buttons inside (the Teach window). Onboarding's footer drives it instead.
    var showControls = false

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            card.frame(width: 260)
            VStack(spacing: 12) {
                CameraStage(state: state, model: model, session: session)
                    .aspectRatio(4.0 / 3.0, contentMode: .fill)
                    .frame(width: 340, height: 255)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.1)))
                chips
            }
        }
    }

    private var card: some View {
        VStack(spacing: 12) {
            if teach.phase == .finished {
                Text("✅").font(.system(size: 64))
                Text("All set").font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Wave now knows your hand. Re-run this any time from the menu.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let t = teach.current {
                ZStack {
                    Circle().stroke(.primary.opacity(0.1), lineWidth: 8)
                    Circle().trim(from: 0, to: ringFraction)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.08), value: ringFraction)
                    if case .countdown(let n) = teach.phase {
                        Text("\(n)").font(.system(size: 54, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                            .id(n).transition(.scale.combined(with: .opacity))
                    } else {
                        Text(t.emoji).font(.system(size: 64))
                    }
                }
                .frame(width: 124, height: 124)
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: teach.phase)
                Text(t.name).font(.system(size: 22, weight: .bold, design: .rounded))
                Text(t.hint).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(status).font(.callout.weight(.medium))
                    .foregroundStyle(isRetry ? Color.orange : Color.primary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 40)
            }
            if showControls { controls }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private var controls: some View {
        if teach.phase == .ready {
            Button("Start") { teach.start() }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        } else if teach.isRunning {
            Button("Skip this one") { teach.skip() }.buttonStyle(.link)
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(teach.targets) { t in
                let isDone = teach.done.contains(t.label)
                let isNow = teach.isRunning && teach.current == t
                Text(t.emoji).font(.system(size: 17))
                    .frame(width: 30, height: 30)
                    .background(isNow ? Color.accentColor.opacity(0.2) : Color.clear, in: Circle())
                    .overlay(alignment: .bottomTrailing) {
                        if isDone {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 12))
                                .foregroundStyle(.white, .green)
                        }
                    }
                    .opacity(isDone || isNow || teach.phase == .ready ? 1 : 0.45)
            }
        }
        .animation(.easeOut(duration: 0.2), value: teach.done)
    }

    private var isRetry: Bool { if case .retry = teach.phase { return true }; return false }

    private var ringFraction: Double {
        switch teach.phase {
        case .capturing: return max(0.02, teach.progress)
        case .retry: return 0
        case .countdown: return 0
        default: return teach.done.contains(teach.current?.label ?? "") ? 1 : 0
        }
    }
    private var ringColor: Color { teach.done.contains(teach.current?.label ?? "") ? .green : .accentColor }

    private var status: String {
        switch teach.phase {
        case .ready: return teach.targets.count > 1 ? "About 30 seconds. I'll ask for each shape in turn." : "I'll count down, then watch your hand."
        case .countdown: return "Get ready, then hold it."
        case .capturing: return "Hold it, and move it around a little."
        case .retry(let why): return why
        case .finished: return ""
        }
    }
}

/// The standalone Teach window (menu, Settings, Practice "Wrong? Teach it", new gestures).
struct TeachWindowView: View {
    @ObservedObject var teach: TeachModel
    @ObservedObject var state: AppState
    @ObservedObject var model: PreviewModel
    let session: AVCaptureSession
    let close: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Text(teach.targets.count == 1 && teach.targets[0].kind != nil
                 ? "Teach Wave: \(teach.targets[0].name)" : "Teach Wave your hand")
                .font(.system(size: 24, weight: .bold, design: .rounded))
            TeachFlowView(teach: teach, state: state, model: model, session: session, showControls: true)
            HStack {
                Text("Nothing here controls your Mac, and nothing is recorded as video.")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                if teach.phase == .finished { Button("Done", action: close).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
                else { Button("Close", action: close) }
            }
        }
        .padding(28)
        .frame(width: 680, height: 480)
    }
}
