import AppKit
import SwiftUI
import Combine
import AVFoundation
import WaveCore

@MainActor
final class AppController: NSObject, NSWindowDelegate, NSPopoverDelegate {
    let state = AppState()
    let preview = PreviewModel()
    private let tracker = HandTracker()
    private let injector = InputInjector()
    private let live = LiveSettings()
    private let timingLog = TimingLog.shared
    private var recorder: FrameRecorder?
    private var lastTimingHUD = Date.distantPast
    private let hud = HUDController()
    private let hotkey = HotKey()

    private var statusItem: NSStatusItem!
    private var popover = NSPopover()
    private var previewPanel: NSPanel?
    private var onboardingWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var gesturesWindow: NSWindow?
    private var teachWindow: NSWindow?
    private var teachModel: TeachModel?
    /// The Teach Wave session that is capturing right now (nil = none): the tracker streams it landmarks.
    private var activeTeach: TeachModel?
    private var cancellables: Set<AnyCancellable> = []
    private var lastAccessibilityNag = Date.distantPast
    private var promptedAccessibility = false
    private var locked = false, asleep = false, screensOff = false

    // MARK: Launch

    func start() {
        _ = UpdateService.shared
        setupStatusItem()
        setupPopover()
        wireTracker()
        wireSystemWatchers()

        state.hotkeyRegistered = hotkey.register { [weak self] in self?.hotkeyPressed() }

        // Keep camera, engine config, icon and the tracker's "send frames" flag in sync.
        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)

        // Poll permissions: Accessibility can be granted at any moment from System Settings.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollPermissions() }
        }
        pollPermissions()
        sync()

        if SafariAutomation.isRunning, state.usesSafari {
            let st = SafariAutomation.status(prompt: false)
            if st != .unknown { state.safariAutomation = st }
        }
        if state.safariAutomation == .allowed { state.safariAllowedBefore = true }
        // Compile the panic site's AppleScript now, off the hot path, so the panic wave never waits on it.
        if case .openWebsite(let url, _) = state.mapping[.openPalm] { SafariPanic.prewarm(urlString: url) }
        // Show setup whenever something required is missing (re-signing resets permissions) or setup changed.
        if let step = state.onboardingStartStep { showOnboarding(startStep: step) }
        else {
            Task { @MainActor in try? await Task.sleep(for: .milliseconds(600)); self.hud.show("✋ \(Brand.name) is \(self.state.isOn ? "on" : "off")", duration: 1.6) }
            // Cold-launching Safari is the single biggest delay in the panic wave. If automation was
            // already allowed before and the panic action opens a website, start it quietly now —
            // never activates, never steals focus, never touches anything of the user's.
            if !SafariAutomation.isRunning, state.safariAllowedBefore,
               case .openWebsite = state.mapping[.openPalm] {
                Task { await SafariAutomation.launchQuietly() }
            }
        }

        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.marklkasdorf.wave.reopen"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showRunningWindow() }
        }
    }

    private func pollPermissions() {
        let trusted = injector.isTrusted
        if trusted != state.accessibilityTrusted { state.accessibilityTrusted = trusted }
        if SafariAutomation.isRunning, state.usesSafari || onboardingWindow != nil {
            let st = SafariAutomation.status(prompt: false)
            if st != .unknown, st != state.safariAutomation { state.safariAutomation = st }
            if st == .allowed { state.safariAllowedBefore = true }
        }
        let before = state.cameraAuth
        state.refreshCameraAuth()
        if before != state.cameraAuth { sync() }
    }

    // MARK: Sync (single place that decides what is running)

    private var suppressInjection: Bool { state.practiceActive || onboardingWindow != nil || teachWindow != nil }

    private func sync() {
        let wantsCamera = (state.isOn || state.previewVisible || state.practiceActive || activeTeach != nil)
            && state.cameraAuth == .authorized && !state.systemSuspended
        if wantsCamera, state.cameraStatus == .idle { tracker.start() }
        if !wantsCamera, state.cameraStatus != .idle { tracker.stop() }
        tracker.setConfig(state.gestureConfig)
        live.set(LiveSnapshot(mapping: state.mapping, isOn: state.isOn, suppress: suppressInjection,
                              trusted: state.accessibilityTrusted, timing: state.showTiming))
        tracker.setWantsFrames(state.previewVisible || state.practiceActive || teachWindow != nil || onboardingWindow != nil)
        tracker.setWantsLandmarks(activeTeach != nil)
        tracker.setSwapHands(state.swapHands)
        updateIcon()
        // Re-prewarm in case Settings just changed the panic website; cached, so a no-op otherwise.
        if case .openWebsite(let url, _) = state.mapping[.openPalm] { SafariPanic.prewarm(urlString: url) }
    }

    func restartCamera() {
        tracker.stop()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            self.state.cameraStatus = .idle
            self.sync()
        }
    }

    // MARK: Tracker wiring

    private func wireTracker() {
        // Gestures are mapped and injected right on the tracker thread (no main-thread hop);
        // the main thread only gets a report afterwards for HUD / Practice / timing.
        let live = self.live, injector = self.injector
        tracker.onEvents = { [weak self] events, captureTime in
            let results = FastPath.run(events, captureTime: captureTime, snap: live.get(), injector: injector)
            Task { @MainActor in self?.report(results) }
        }
        tracker.onHold = { [weak self] r in Task { @MainActor in self?.holdChanged(r) } }
        tracker.onLandmarks = { [weak self] f in Task { @MainActor in self?.activeTeach?.ingest(f) } }
        tracker.onFrame = { [weak self] frame in
            Task { @MainActor in
                guard let self else { return }
                self.preview.points = frame.viewPoints
                self.preview.pose = frame.pose
                self.preview.aspect = frame.aspect
                self.preview.source = frame.source
                self.preview.confidence = frame.confidence
                if frame.pose != .none, frame.pose != self.preview.lastPose { self.preview.lastPose = frame.pose }
            }
        }
        tracker.onStatus = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                if self.state.cameraStatus != status { self.state.cameraStatus = status }
                if status != .running { self.preview.clear() }
            }
        }
    }

    // MARK: Gesture events -> (your mapping) -> HUD + input

    /// Main-thread follow-up for events the tracker thread already acted on.
    private func report(_ results: [FastResult]) {
        for r in results {
            let e = r.event
            let kind = GestureKind.kind(for: e)
            let action = state.mapping[kind]
            guard action != .none else { continue }
            if r.needsAccessibility { nagAccessibility() }

            var timing = ""
            if state.showTiming, let ms = r.latencyMs {
                timing = String(format: " · %.0f ms", ms)
                if case .held = e {} else {
                    timingLog.write(String(format: "%@ -> %@ %.1f ms", kind.rawValue, action.summary, ms))
                }
            }

            switch e {
            case .held:
                guard action.isHeldScroll else { continue }
                if state.practiceActive { state.practiceDone.insert(kind) }
                flash(state.mapping.hudText(kind), for: kind, minGap: 1.0, live: true)
            case .thumbUp(let rep), .thumbDown(let rep):
                if rep && !action.isVolume { continue }       // only volume repeats
                if action.isHeldScroll { continue }            // handled by the streaming events
                if state.practiceActive { state.practiceDone.insert(kind) }
                if !rep { playTick() }                         // volume repeats stay silent
                afterFast(action, for: kind, timing: timing)
            default:
                if state.practiceActive { state.practiceDone.insert(kind) }
                playTick()
                afterFast(action, for: kind, timing: timing)
            }
        }
    }

    /// The pose being held toward its action. With the bubble on: a ring that fills in its capsule
    /// (every pose). With it off: only the old open-palm panic ring.
    private func holdChanged(_ r: HoldReport?) {
        guard state.isOn || state.practiceActive, !state.systemSuspended else { return }
        guard let r else { hud.bubbleCancel(); return }
        guard r.fraction > 0.05 else { return }
        if state.showBubble {
            hud.bubbleProgress(emoji: emoji(for: GestureKind.kind(for: r.pose)), fraction: r.fraction)
        } else if r.pose == .openPalm, state.mapping.isActive(.openPalm) {
            hud.showRing(r.fraction)
        }
    }

    private func emoji(for kind: GestureKind) -> String { state.info(kind).emoji }

    /// Soft tick on fire (never for held repeats).
    private func playTick() {
        guard state.sounds, state.isOn || state.practiceActive else { return }
        NSSound(named: "Tink")?.play()
    }

    private func afterFast(_ action: GestureAction, for kind: GestureKind, timing: String) {
        if suppressInjection {                                // Practice / onboarding: show, never do
            flash(state.mapping.hudText(kind), for: kind, minGap: action.isVolume ? 0.4 : 0)
            return
        }
        guard state.isOn else { return }
        switch action {
        case .volumeUp, .volumeDown:
            guard state.showHUD, injector.isTrusted else { return }
            let up = action == .volumeUp
            hud.hideBubble()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                self.hud.showVolume(up: up, level: SystemVolume.level())
            }
        case .openWebsite(let url, let fullScreen):
            guard GestureActionURL.safe(url) != nil else {
                hud.show("Set a website in \(Brand.name) Settings", duration: 2); return
            }
            flash(state.mapping.hudText(kind), for: kind)
            openWebsite(url, fullScreen: fullScreen, firedAt: Date())
        case .openApp(let path):
            guard !path.isEmpty else { hud.show("Choose an app in \(Brand.name) Settings", duration: 2); return }
            flash(state.mapping.hudText(kind), for: kind)
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        case .missionControl:
            flash(state.mapping.hudText(kind), for: kind)
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        case .scrollUpHeld, .scrollDownHeld, .none:
            break
        default:
            flash(state.mapping.hudText(kind) + timing, for: kind)    // HUD never blocks injection: that already happened
        }
    }

    private func nagAccessibility() {
        state.accessibilityTrusted = false
        // Never fail silently: tell the user, at most every 5 seconds.
        if Date().timeIntervalSince(lastAccessibilityNag) > 5 {
            lastAccessibilityNag = Date()
            hud.show("\(Brand.name) needs Accessibility permission — open its menu", duration: 2.5)
        }
    }

    /// Settings -> Test and onboarding go through the same main-thread path.
    private func perform(_ action: GestureAction, for kind: GestureKind) {
        afterFast(action, for: kind, timing: "")
    }

    /// Opens the website; "Safari full screen" is the panic-wave style (fresh window, never touches others).
    private func openWebsite(_ url: String, fullScreen: Bool, firedAt: Date = Date()) {
        if fullScreen {
            Task { @MainActor in
                let outcome = await SafariPanic.open(urlString: url, fullScreen: true, firedAt: firedAt)
                self.state.panicFellBack = (outcome == .deniedFellBack)
                if outcome == .deniedFellBack {
                    self.state.safariAutomation = .denied
                    self.hud.show("Opened in Safari — allow Automation for a full-screen window", duration: 3)
                }
            }
        } else if let s = GestureActionURL.safe(url), let u = URL(string: s) {
            NSWorkspace.shared.open(u)
        }
    }

    /// Settings → "Test": runs the panic gesture's action without needing the wave.
    func testPanic() {
        let action = state.mapping[.openPalm]
        guard case .openWebsite = action else { perform(action, for: .openPalm); return }
        // A test is a real run even while Settings is open.
        if case .openWebsite(let url, let fs) = action {
            guard GestureActionURL.safe(url) != nil else { hud.show("Type a website first", duration: 2); return }
            hud.show(state.mapping.hudText(.openPalm))
            openWebsite(url, fullScreen: fs)
        }
    }

    // MARK: Teach Wave

    static var teachRecordingsDirectory: URL { recordingsDirectory.appendingPathComponent("teach", isDirectory: true) }

    /// A teach session for these gestures (nil = every gesture that has an action, plus your own).
    func makeTeach(kinds: [GestureKind]?, includeRest: Bool) -> TeachModel {
        let custom = state.customGestures
        let list = kinds ?? (GestureKind.builtIns.filter { state.mapping.isActive($0) } + custom.map(\.kind))
        var targets = list.map { TeachTarget.make($0, custom: custom) }
        if includeRest { targets.append(.rest) }
        let t = TeachModel(targets: targets, hand: state.dominantHand)
        t.commit = { [weak self] label, feats in self?.commitTaught(label: label, features: feats) }
        t.saveRecording = { [weak self] r in
            guard let self else { return }
            r.save(into: Self.teachRecordingsDirectory, version: self.appVersionString)
        }
        t.onBegin = { [weak self, weak t] in
            guard let self, let t else { return }
            self.activeTeach = t
            self.state.teachActive = true
            self.tracker.resetEngine()
            self.sync()
        }
        t.onEnd = { [weak self, weak t] in
            guard let self else { return }
            if self.activeTeach === t { self.activeTeach = nil }
            self.state.teachActive = false
            self.tracker.resetEngine()
            self.sync()
        }
        return t
    }

    /// Open the Teach Wave window (menu, Settings, "Wrong? Teach it", a new gesture).
    func showTeach(kinds: [GestureKind]?, includeRest: Bool) {
        popover.performClose(nil)
        teachWindow?.close()
        let t = makeTeach(kinds: kinds, includeRest: includeRest)
        guard !t.targets.isEmpty else {
            hud.show("Turn on a gesture in Settings first", duration: 2); return
        }
        let view = TeachWindowView(teach: t, state: state, model: preview, session: tracker.session,
                                   close: { [weak self] in self?.teachWindow?.close() })
        let w = makeWindow(title: "Teach \(Brand.name)", view: view)
        teachWindow = w
        teachModel = t
        present(w)
        if state.cameraAuth == .notDetermined { requestCamera() }
        sync()
    }

    /// Replace only this label's samples in the model and save it.
    private func commitTaught(label: String, features: [[Float]]) {
        var m = state.poseModel ?? PoseModel()
        m.replace(label: label, with: features)
        state.poseModel = m
        try? m.save(to: AppState.modelURL)
    }

    func forgetTaught() {
        state.poseModel = nil
        try? FileManager.default.removeItem(at: AppState.modelURL)
        hud.show("\(Brand.name) forgot your hand")
    }

    /// "+ New gesture": add it with its action, then teach it right away.
    func createCustom(name: String, emoji: String, action: GestureAction) {
        guard state.customGestures.count < CustomGesture.limit else { return }
        let g = CustomGesture(name: name, emoji: emoji)
        state.customGestures.append(g)
        state.mapping[g.kind] = action
        showTeach(kinds: [g.kind], includeRest: false)
    }

    func deleteCustom(_ kind: GestureKind) {
        guard case .custom(let id) = kind else { return }
        state.customGestures.removeAll { $0.id == id }
        state.mapping.remove(kind)
        if var m = state.poseModel, m.has(kind.modelLabel) {
            m.remove(label: kind.modelLabel)
            if m.isEmpty {
                state.poseModel = nil
                try? FileManager.default.removeItem(at: AppState.modelURL)
            } else {
                state.poseModel = m
                try? m.save(to: AppState.modelURL)
            }
        }
    }

    // MARK: Hand recorder (landmarks only, no video)

    static var recordingsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wave/recordings", isDirectory: true)
    }

    private var appVersionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }

    /// Start (or switch target of) a recording. One file per target gesture.
    func startRecording(target: GestureKind?) {
        stopRecording()
        let r = FrameRecorder(gesture: target, sensitivity: state.sensitivity)
        recorder = r
        tracker.setRecorder(r)
        state.recording = true
    }

    func stopRecording() {
        tracker.setRecorder(nil)
        if let r = recorder, let url = r.save(into: Self.recordingsDirectory, version: appVersionString) {
            state.recordingSaved.append(url)
        }
        recorder = nil
        state.recording = false
    }

    func revealRecordings() {
        try? FileManager.default.createDirectory(at: Self.recordingsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.recordingsDirectory)
    }

    // MARK: Safari (Automation) consent

    func requestSafariAutomation() {
        Task { @MainActor in
            await SafariAutomation.launchQuietly()
            // The consent dialog blocks until answered, so ask off the main thread.
            let result = await Task.detached { SafariAutomation.status(prompt: true) }.value
            self.state.safariAutomation = result
            if result == .allowed { self.state.safariAllowedBefore = true }
        }
    }

    /// Entering the Safari step: if Safari is already running, we may already know the answer.
    func prepareSafariStep() {
        if SafariAutomation.isRunning {
            let st = SafariAutomation.status(prompt: false)
            if st != .unknown { state.safariAutomation = st }
        }
    }

    func openAutomationSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    /// "It worked" feedback: the pose bubble pops with the action's name; with the bubble off (or
    /// "show timing" on, which needs the text) the old small pill.
    private func flash(_ text: String, for kind: GestureKind? = nil, minGap: Double = 0, live: Bool = false) {
        if state.showBubble, !state.showTiming, let kind {
            let label = state.mapping[kind].shortName
            if live { hud.bubbleLive(emoji: emoji(for: kind), label: label) }
            else { hud.bubbleFire(emoji: emoji(for: kind), label: label) }
            return
        }
        guard state.showHUD else { return }
        hud.show(text, minGap: minGap)
    }

    // MARK: Actions (menu, onboarding, hotkey)

    func setOn(_ on: Bool) {
        state.isOn = on
        tracker.resetEngine()
        hud.show(on ? "\(Brand.name) is on" : "\(Brand.name) is off")
        if on {
            if state.cameraAuth == .notDetermined { requestCamera() }
            if !injector.isTrusted, !promptedAccessibility { promptedAccessibility = true; requestAccessibility() }
        }
        sync()
    }

    private func hotkeyPressed() { setOn(!state.isOn) }

    func requestCamera() {
        AVCaptureDevice.requestAccess(for: .video) { _ in
            Task { @MainActor in
                self.state.refreshCameraAuth()
                self.sync()
            }
        }
    }

    func openCameraSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
    }

    func requestAccessibility() {
        // Registers the app in the Accessibility list (so it is there to switch on), then opens the pane.
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    func setPracticeActive(_ on: Bool) {
        if on == state.practiceActive { return }
        if !on, state.recording { stopRecording() }
        state.practiceActive = on
        if on { state.practiceDone = []; tracker.resetEngine() }
        sync()
    }

    func finishOnboarding() {
        state.onboardingDone = true
        onboardingWindow?.close()
        hud.show("\(Brand.name) is ready — show your hand")
    }

    func quit() { NSApp.terminate(nil) }

    // MARK: Windows

    func showOnboarding(startStep: Int = 0) {
        presentOnboarding(standalone: false, title: "Welcome to \(Brand.name)", startStep: startStep)
        hud.show("✋ \(Brand.name) is \(state.isOn ? "on" : "off")", duration: 1.6)
    }

    private var runningWindow: NSWindow?

    /// Opening Wave.app again while it runs: show where everything is (the menu bar icon can hide behind the notch).
    func showRunningWindow() {
        popover.performClose(nil)
        if runningWindow == nil {
            runningWindow = makeWindow(title: Brand.name, view: RunningView(state: state, controller: self))
        }
        present(runningWindow!)
    }

    func showPractice() {
        popover.performClose(nil)
        presentOnboarding(standalone: true, title: "\(Brand.name) Practice")
    }

    private func presentOnboarding(standalone: Bool, title: String, startStep: Int = 0) {
        if let w = onboardingWindow { w.close() }
        let view = OnboardingView(state: state, model: preview, controller: self,
                                  session: tracker.session, standalone: standalone, startStep: startStep)
        let w = makeWindow(title: title, view: view)
        onboardingWindow = w
        present(w)
    }

    func showSettings() {
        popover.performClose(nil)
        state.showDebug = NSEvent.modifierFlags.contains(.option)
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "\(Brand.name) Settings", view: SettingsView(state: state, controller: self))
        }
        present(settingsWindow!)
    }

    func showGestures() {
        popover.performClose(nil)
        if gesturesWindow == nil {
            gesturesWindow = makeWindow(title: "\(Brand.name) Gestures", view: GesturesView(state: state, openPractice: { [weak self] in
                self?.gesturesWindow?.close()
                self?.showPractice()
            }))
        }
        present(gesturesWindow!)
    }

    private func makeWindow<V: View>(title: String, view: V) -> NSWindow {
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        return w
    }

    private func present(_ w: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        if w === teachWindow {
            teachModel?.cancel(); teachModel = nil; teachWindow = nil
        } else if w === onboardingWindow {
            activeTeach?.cancel()
            onboardingWindow = nil
            state.onboardingDone = true      // never nag again; Practice lives in the menu
            setPracticeActive(false)
            state.onboardingVersion = AppState.currentOnboardingVersion
        } else if w === runningWindow { runningWindow = nil }
        else if w === settingsWindow { settingsWindow = nil }
        else if w === gesturesWindow { gesturesWindow = nil }
        sync()
    }

    // Floating camera
    func toggleCameraPreview() {
        popover.performClose(nil)
        if state.previewVisible { closePreview() } else { openPreview() }
    }

    private func openPreview() {
        if state.cameraAuth == .notDetermined { requestCamera() }
        let w: CGFloat = 280, h: CGFloat = 210
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: FloatingPreview(
            state: state, model: preview, session: tracker.session, close: { [weak self] in self?.closePreview() }))
        if let s = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - w - 20, y: s.visibleFrame.minY + 20))
        }
        panel.orderFrontRegardless()
        previewPanel = panel
        state.previewVisible = true
    }

    private func closePreview() {
        previewPanel?.orderOut(nil)
        previewPanel = nil
        state.previewVisible = false
        preview.clear()
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover(_:))
        statusItem.button?.setAccessibilityLabel(Brand.name)
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuView(state: state, controller: self))
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        pollPermissions()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let name: String
        var tint: NSColor?
        name = state.isOn ? "hand.raised.fill" : "hand.raised.slash"
        if state.isOn, !state.problems.isEmpty { tint = .systemOrange }
        let base = NSImage(systemSymbolName: name, accessibilityDescription: Brand.name)
        if let tint, let base {
            let cfg = NSImage.SymbolConfiguration(paletteColors: [tint])
            let img = base.withSymbolConfiguration(cfg)
            img?.isTemplate = false
            button.image = img
        } else {
            base?.isTemplate = true
            button.image = base
        }
    }

    // MARK: Sleep / lock

    private func wireSystemWatchers() {
        let ws = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, center: NotificationCenter = ws, _ body: @escaping @MainActor (AppController) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if let self { body(self); self.applySuspension() } }
            }
        }
        watch(NSWorkspace.willSleepNotification) { $0.asleep = true }
        watch(NSWorkspace.didWakeNotification) { $0.asleep = false }
        watch(NSWorkspace.screensDidSleepNotification) { $0.screensOff = true }
        watch(NSWorkspace.screensDidWakeNotification) { $0.screensOff = false }
        let dn = DistributedNotificationCenter.default()
        watch(Notification.Name("com.apple.screenIsLocked"), center: dn) { $0.locked = true }
        watch(Notification.Name("com.apple.screenIsUnlocked"), center: dn) { $0.locked = false }
    }

    private func applySuspension() {
        let s = asleep || locked || screensOff
        if s != state.systemSuspended { state.systemSuspended = s }
        sync()
    }
}
