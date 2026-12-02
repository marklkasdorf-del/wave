import SwiftUI
import AVFoundation
import WaveCore

/// First-run flow (7 steps). Also used as the standalone "Practice" window (starts on the last step).
struct OnboardingView: View {
    @ObservedObject var state: AppState
    @ObservedObject var model: PreviewModel
    let controller: AppController
    let session: AVCaptureSession
    let standalone: Bool
    @State private var step: Int
    @StateObject private var teach: TeachModel

    private enum Step { static let welcome = 0, camera = 1, access = 2, safari = 3, hand = 4, teach = 5, practice = 6 }
    private static let stepCount = 7

    init(state: AppState, model: PreviewModel, controller: AppController, session: AVCaptureSession, standalone: Bool, startStep: Int = 0) {
        self.state = state; self.model = model; self.controller = controller
        self.session = session; self.standalone = standalone
        _step = State(initialValue: standalone ? Step.practice : startStep)
        _teach = StateObject(wrappedValue: controller.makeTeach(kinds: nil, includeRest: true))
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case Step.welcome: welcome
                case Step.camera: camera
                case Step.access: accessibility
                case Step.safari: safari
                case Step.hand: handPicker
                case Step.teach: teachStep
                default: practice
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .id(step)

            footer
        }
        .padding(28)
        .frame(width: 700, height: 580)
        .clipped()
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: step)
        .onChange(of: state.accessibilityTrusted) { _, trusted in
            if trusted && step == Step.access { step = Step.safari }
        }
        .onChange(of: step) { old, s in
            controller.setPracticeActive(s == Step.practice)
            if s == Step.safari { controller.prepareSafariStep() }
            if old == Step.teach { teach.cancel() }
        }
        .onChange(of: state.safariAutomation) { _, st in
            if st == .allowed && step == Step.safari { step = Step.hand }
        }
        .onAppear { controller.setPracticeActive(step == Step.practice) }
    }

    /// One look for every step: a big tinted icon (or emoji), a title and a short message.
    private func stepHeader(symbol: String? = nil, emoji: String? = nil, tint: Color = .accentColor,
                            title: String, message: String) -> some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(tint.opacity(0.14))
                if let emoji { Text(emoji).font(.system(size: 54)) }
                else if let symbol { Image(systemName: symbol).font(.system(size: 44, weight: .medium)).foregroundStyle(tint) }
            }
            .frame(width: 96, height: 96)
            Text(title).font(.system(size: 28, weight: .bold, design: .rounded)).multilineTextAlignment(.center)
            Text(message).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 480).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Steps

    private static let stripKinds: [GestureKind] = [.point, .peace, .fist, .thumbUp, .openPalm]

    private var welcome: some View {
        VStack(spacing: 18) {
            Spacer()
            stepHeader(symbol: "hand.raised.fill", title: "Welcome to \(Brand.name)",
                       message: "Control any app on your Mac with your hand, using your webcam.")
            HStack(spacing: 18) {
                ForEach(Self.stripKinds.compactMap { k in GestureCatalog.all.first { $0.kind == k } }) { info in
                    VStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.12))
                            GestureGlyph(info: info, size: 30)
                        }.frame(width: 72, height: 60)
                        Text(info.name).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top, 8)
            Spacer()
        }
    }

    private var camera: some View {
        VStack(spacing: 16) {
            Spacer()
            stepHeader(symbol: state.cameraAuth == .authorized ? "checkmark.circle.fill" : "video.fill",
                       tint: state.cameraAuth == .authorized ? .green : .accentColor,
                       title: "Let \(Brand.name) see your hand", message: cameraMessage)
            Spacer()
        }
    }

    private var cameraMessage: String {
        switch state.cameraAuth {
        case .authorized: return "Camera is on. Nothing is recorded, and video never leaves your Mac."
        case .denied: return "Camera access is blocked. Open Settings, switch \(Brand.name) on under Camera, then come back."
        case .notDetermined: return "\(Brand.name) watches your hand to turn gestures into controls. Video never leaves your Mac."
        }
    }

    private var accessibility: some View {
        VStack(spacing: 16) {
            Spacer()
            stepHeader(symbol: "keyboard.fill", title: "Let \(Brand.name) press keys for you",
                       message: "So \(Brand.name) can press keys, scroll and click on your behalf. Switch \(Brand.name) on in the list that opens — this page moves on by itself.")
            Spacer()
        }
    }

    private var safari: some View {
        VStack(spacing: 16) {
            Spacer()
            stepHeader(symbol: state.safariAutomation == .allowed ? "checkmark.circle.fill" : "safari.fill",
                       tint: state.safariAutomation == .allowed ? .green : .accentColor,
                       title: "Let \(Brand.name) open Safari", message: safariMessage)
            Spacer()
        }
    }

    private var safariMessage: String {
        switch state.safariAutomation {
        case .allowed: return "All set. The open-palm panic can now open a full-screen Safari window instantly."
        case .denied: return "Safari control is blocked. Open Settings, switch \(Brand.name) on under Safari, then come back."
        case .unknown: return "For the panic pose (hold an open palm to jump to your panic website). macOS will ask once. Nothing opens now."
        }
    }

    private var handPicker: some View {
        VStack(spacing: 22) {
            Spacer()
            Text("Which hand will you wave with?").font(.system(size: 28, weight: .bold, design: .rounded))
            HStack(spacing: 20) {
                handCard(.left, title: "Left")
                handCard(.right, title: "Right")
            }
            Text("\(Brand.name) only watches this hand, so your other one is free for the trackpad.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            Spacer()
        }
    }

    private func handCard(_ hand: WaveCore.Chirality, title: String) -> some View {
        let on = state.dominantHand == hand
        return Button { state.dominantHand = hand } label: {
            VStack(spacing: 10) {
                Text("✋").font(.system(size: 78))
                    .scaleEffect(x: hand == .left ? -1 : 1, y: 1)   // the left card faces the other way
                Text(title).font(.system(size: 20, weight: .semibold, design: .rounded))
            }
            .frame(width: 190, height: 170)
            .background(on ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(on ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: on ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if on { Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white, Color.accentColor).padding(10) }
            }
            .scaleEffect(on ? 1.03 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
        }
        .buttonStyle(.plain)
    }

    private var teachStep: some View {
        VStack(spacing: 14) {
            Text("Teach \(Brand.name) your hand").font(.system(size: 28, weight: .bold, design: .rounded))
            Text("Everyone's hand is a bit different. About 30 seconds, and \(Brand.name) gets a lot more accurate. You can skip this.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
            TeachFlowView(teach: teach, state: state, model: model, session: session)
                .padding(.top, 6)
        }
        .onAppear { controller.setPracticeActive(false) }
    }

    private var practice: some View {
        VStack(spacing: 14) {
            Text(standalone ? "Practice" : "Try it out").font(.system(size: 28, weight: .bold, design: .rounded))
            HStack(alignment: .top, spacing: 20) {
                CameraStage(state: state, model: model, session: session)
                    .aspectRatio(4.0 / 3.0, contentMode: .fill)
                    .frame(width: 340, height: 255)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(GestureCatalog.active(state.mapping, custom: state.customGestures)) { info in
                            HStack(spacing: 10) {
                                Image(systemName: state.practiceDone.contains(info.kind) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(state.practiceDone.contains(info.kind) ? Color.green : Color.secondary)
                                    .font(.title3)
                                Text(info.emoji)
                                Text(info.practiceHint).font(.callout)
                                    .foregroundStyle(state.practiceDone.contains(info.kind) ? .secondary : .primary)
                                Spacer(minLength: 0)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 255)
            }
            lastSeenRow
            Text(practiceHint).font(.callout).foregroundStyle(.secondary)
            recorderRow
            Text("Nothing you do here controls your Mac — it's just practice.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    /// "Last I saw: ✌️ Peace sign" + "Wrong? Teach it": clicking jumps straight into re-teaching the
    /// gesture Practice is asking for (the one you were actually doing); the arrow picks another.
    @ViewBuilder private var lastSeenRow: some View {
        let active = GestureCatalog.active(state.mapping, custom: state.customGestures)
        HStack(spacing: 12) {
            if model.lastPose != .none {
                let info = state.info(GestureKind.kind(for: model.lastPose))
                Text("Last I saw: \(info.emoji) \(info.name)").font(.callout.weight(.medium))
            } else {
                Text("Last I saw: nothing yet").font(.callout).foregroundStyle(.secondary)
            }
            Menu {
                ForEach(active) { info in
                    Button("\(info.emoji) \(info.name)") { controller.showTeach(kinds: [info.kind], includeRest: false) }
                }
            } label: {
                Label("Wrong? Teach it", systemImage: "wand.and.stars")
            } primaryAction: {
                if let t = practiceTarget ?? active.first?.kind { controller.showTeach(kinds: [t], includeRest: false) }
            }
            .menuStyle(.button).controlSize(.small).fixedSize()
            .help("Re-teach the gesture you were trying to make")
        }
    }

    /// The gesture Practice is currently asking for: the first active one not yet done.
    private var practiceTarget: GestureKind? {
        GestureCatalog.active(state.mapping, custom: state.customGestures).first { !state.practiceDone.contains($0.kind) }?.kind
    }

    private var recorderRow: some View {
        HStack(spacing: 10) {
            Button {
                if state.recording { controller.stopRecording() } else { controller.startRecording(target: practiceTarget) }
            } label: {
                Label(state.recording ? "Stop recording" : "Record", systemImage: state.recording ? "stop.circle.fill" : "record.circle")
            }
            .controlSize(.small)
            .tint(state.recording ? .red : nil)
            if state.recording {
                Text("Recording hand points only (no video) for “\(practiceTarget.map { state.info($0).name } ?? "any gesture")”")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !state.recordingSaved.isEmpty {
                Text("Saved \(state.recordingSaved.count) recording\(state.recordingSaved.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                Button("Show folder") { controller.revealRecordings() }.buttonStyle(.link).font(.caption)
            }
        }
        .onChange(of: practiceTarget) { _, new in
            if state.recording { controller.startRecording(target: new) }   // new target = new file
        }
    }

    private var practiceHint: String {
        if state.cameraAuth != .authorized { return "Camera isn't on yet — go back a step to allow it." }
        if model.points == nil { return "Hold a hand up to the camera, about an arm's length away." }
        let left = GestureCatalog.active(state.mapping, custom: state.customGestures).filter { !state.practiceDone.contains($0.kind) }.count
        return left == 0 ? "You've got them all. Nice." : "\(left) left to try."
    }

    // MARK: Footer

    private var canSkip: Bool { !standalone && ((Step.camera...Step.safari).contains(step) || step == Step.teach) }

    /// Skip on the left, step dots in the middle, the primary button always bottom-right.
    private var footer: some View {
        HStack(spacing: 12) {
            Button("Skip for now") {
                if step == Step.teach { teach.cancel() }
                step += 1
            }
            .buttonStyle(.link).font(.callout)
            .opacity(canSkip ? 1 : 0).disabled(!canSkip)
            .frame(width: 130, alignment: .leading)

            Spacer()
            if !standalone {
                HStack(spacing: 8) {
                    ForEach(0..<Self.stepCount, id: \.self) { i in
                        Capsule().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: i == step ? 18 : 7, height: 7)
                    }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
            }
            Spacer()

            Button(action: primaryAction) {
                Text(primaryTitle).font(.headline).frame(minWidth: 110).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(step == Step.teach && teach.isRunning)
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.top, 8)
    }

    private var primaryTitle: String {
        switch step {
        case Step.welcome: return "Get Started"
        case Step.camera:
            switch state.cameraAuth { case .authorized: return "Continue"; case .denied: return "Open Settings"; case .notDetermined: return "Allow Camera" }
        case Step.access: return state.accessibilityTrusted ? "Continue" : "Open Settings"
        case Step.safari:
            switch state.safariAutomation { case .allowed: return "Continue"; case .denied: return "Open Settings"; case .unknown: return "Allow Safari" }
        case Step.hand: return "Continue"
        case Step.teach:
            if teach.phase == .finished { return "Continue" }
            return teach.isRunning ? "Teaching…" : "Start"
        default: return "Done"
        }
    }

    private func primaryAction() {
        switch step {
        case Step.welcome: step = Step.camera
        case Step.camera:
            switch state.cameraAuth {
            case .authorized: step = Step.access
            case .denied: controller.openCameraSettings()
            case .notDetermined: controller.requestCamera()
            }
        case Step.access:
            if state.accessibilityTrusted { step = Step.safari } else { controller.requestAccessibility() }
        case Step.safari:
            switch state.safariAutomation {
            case .allowed: step = Step.hand
            case .denied: controller.openAutomationSettings()
            case .unknown: controller.requestSafariAutomation()
            }
        case Step.hand: step = Step.teach
        case Step.teach:
            if teach.phase == .finished { step = Step.practice } else if !teach.isRunning { teach.start() }
        default:
            controller.finishOnboarding()
        }
    }
}
