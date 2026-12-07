import AppKit
import CoreServices
import ApplicationServices

enum AutomationStatus: Equatable { case unknown, allowed, denied }

/// "Wave may control Safari" (macOS Automation permission).
enum SafariAutomation {
    static let bundleID = "com.apple.Safari"

    static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// Blocking when `prompt` is true (the system dialog is up). Call from a background thread then.
    /// Safari must be running, otherwise macOS can't answer and we report .unknown.
    static func status(prompt: Bool) -> AutomationStatus {
        guard isRunning else { return .unknown }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        let r = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt)
        switch r {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .unknown        // not asked yet (-1744), or Safari not answering
        }
    }

    /// Starts Safari in the background (no window pop-up) so the consent question can be asked.
    static func launchQuietly() async {
        guard !isRunning, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.hides = true
        cfg.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        for _ in 0..<30 where !isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

/// Opens a URL in a FRESH Safari window and makes that window macOS full screen.
/// Never quits, closes or hides anything else.
///
/// Speed matters here: this is the panic-wave path — a slow-opening tab defeats the point.
/// Every step is built to get the page on screen, full-size, as fast as possible:
///  - the AppleScript is compiled once per URL and cached (`prewarm`/`compiledScript`), never
///    recompiled on the hot path;
///  - the script creates the document BEFORE activating Safari, so Safari never flashes whatever
///    window it had before;
///  - the new window is polled for every ~18 ms (not 100 ms) up to the same ~2 s ceiling;
///  - the instant it's found, it's snapped to its screen's full frame directly (AXPosition/AXSize) —
///    that's instant — and ONLY THEN does the (slow, animated) AXFullScreen request go out. The page
///    is already full-size on screen while that animation finishes.
@MainActor
enum SafariPanic {
    enum Outcome { case openedFullScreenRequest, openedPlain, deniedFellBack, failed }

    private static var scripts: [String: NSAppleScript] = [:]
    /// ~2 s ceiling, polled every ~18 ms instead of the old 100 ms.
    private static let pollStep = Duration.milliseconds(18)
    private static let pollTries = 110          // 110 * 18 ms ≈ 2.0 s

    /// Compiles (and caches) this URL's AppleScript ahead of time, off the hot path — call at launch
    /// and whenever the panic website setting changes. A no-op once that URL is already cached.
    static func prewarm(urlString: String) {
        guard let normalized = GestureActionURL.safe(urlString) else { return }
        _ = compiledScript(for: normalized)
    }

    /// `make new document` BEFORE `activate`: Safari never flashes an old window first.
    private static func compiledScript(for normalizedURL: String) -> NSAppleScript? {
        if let cached = scripts[normalizedURL] { return cached }
        let source = """
        tell application "Safari"
            make new document with properties {URL:"\(normalizedURL)"}
            activate
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return nil }
        var err: NSDictionary?
        script.compileAndReturnError(&err)   // compile now, so executeAndReturnError below is pure execution
        scripts[normalizedURL] = script
        return script
    }

    @discardableResult
    static func open(urlString: String, fullScreen: Bool, firedAt: Date = Date()) async -> Outcome {
        func markMs() -> Int { Int(Date().timeIntervalSince(firedAt) * 1000) }
        var marks: [String] = ["fired=0ms"]

        let normalized = GestureActionURL.safe(urlString)
        guard let normalized, let url = URL(string: normalized) else {
            logTiming(marks, outcome: .failed)
            return .failed
        }

        let before = windowList()
        var outcome: Outcome = .openedPlain

        if let script = compiledScript(for: normalized) {
            var err: NSDictionary?
            script.executeAndReturnError(&err)
            if let err {
                // Not allowed (-1743) or anything else: still get the page up in Safari, and tell the user why.
                let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                await openViaWorkspace(url)
                outcome = (code == -1743) ? .deniedFellBack : .failed
            }
        } else {
            await openViaWorkspace(url)
            outcome = .failed
        }
        marks.append("script=\(markMs())ms")

        guard fullScreen, AXIsProcessTrusted() else {
            logTiming(marks, outcome: outcome)
            return outcome
        }

        // Poll for the new window every ~18 ms (same ~2 s ceiling as before, just much finer-grained).
        for _ in 0..<pollTries {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SafariAutomation.bundleID).first else {
                try? await Task.sleep(for: pollStep); continue
            }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            if let win = newWindow(in: ax, before: before) {
                marks.append("found=\(markMs())ms")
                coverInstantly(win)                             // instant: full-size on screen right now
                marks.append("filled=\(markMs())ms")
                if isFullScreen(win) {
                    marks.append("fullscreen=\(markMs())ms")
                    logTiming(marks, outcome: .openedFullScreenRequest)
                    return .openedFullScreenRequest
                }
                let r = AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, kCFBooleanTrue)
                marks.append("fullscreen=\(markMs())ms")
                logTiming(marks, outcome: .openedFullScreenRequest)
                if r == .success { return .openedFullScreenRequest }
                // Attribute refused: fall back to the keyboard shortcut (Control+Command+F) aimed at Safari.
                sendFullScreenShortcut(pid: app.processIdentifier)
                return .openedFullScreenRequest
            }
            try? await Task.sleep(for: pollStep)
        }
        marks.append("found=timeout(\(markMs())ms)")
        logTiming(marks, outcome: outcome)
        return outcome
    }

    private static func openViaWorkspace(_ url: URL) async {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SafariAutomation.bundleID) {
            _ = try? await NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: cfg)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Timing log (always on — ~/Library/Logs/Wave.log, prefix PANIC)

    private static let timingLog = TimingLog.shared

    private static func logTiming(_ marks: [String], outcome: Outcome) {
        timingLog.write("PANIC \(marks.joined(separator: " ")) outcome=\(outcome)")
    }

    // MARK: Accessibility helpers

    private static func windowList() -> [AXUIElement] {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SafariAutomation.bundleID).first,
              AXIsProcessTrusted() else { return [] }
        return windows(of: AXUIElementCreateApplication(app.processIdentifier))
    }

    private static func windows(of ax: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v) == .success else { return [] }
        return (v as? [AXUIElement]) ?? []
    }

    private static func newWindow(in ax: AXUIElement, before: [AXUIElement]) -> AXUIElement? {
        let now = windows(of: ax)
        if let fresh = now.first(where: { w in !before.contains(where: { CFEqual($0, w) }) }) { return fresh }
        if before.isEmpty {   // Safari had no windows: the only/focused one is ours
            var f: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &f) == .success, let f {
                return (f as! AXUIElement)
            }
        }
        return nil
    }

    private static func isFullScreen(_ win: AXUIElement) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &v) == .success else { return false }
        return (v as? Bool) ?? false
    }

    private static func sendFullScreenShortcut(pid: pid_t) {
        let F: CGKeyCode = 3
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: F, keyDown: down)
            e?.flags = [.maskControl, .maskCommand]
            e?.postToPid(pid)
        }
    }

    /// Instantly resizes/repositions the window to cover its screen's full frame — no animation —
    /// so the page is visible full-size right away, while the (slow) AXFullScreen space transition
    /// that follows catches up.
    private static func coverInstantly(_ win: AXUIElement) {
        guard let (origin, size) = fullFrame(forScreenOf: win) else { return }
        var pos = origin
        if let posValue = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posValue)
        }
        var sz = size
        if let sizeValue = AXValueCreate(.cgSize, &sz) {
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeValue)
        }
    }

    /// AX position/size are top-left-origin, y-down, relative to the primary screen's top-left.
    /// NSScreen frames are bottom-left-origin, y-up, in the same shared coordinate space. Converts
    /// between the two to find which screen the window is on and that screen's full AX frame.
    private static func fullFrame(forScreenOf win: AXUIElement) -> (origin: CGPoint, size: CGSize)? {
        guard let primary = NSScreen.screens.first else { return nil }
        let primaryHeight = primary.frame.height

        var target = NSScreen.main ?? primary
        var axPos = CGPoint.zero
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &v) == .success, let v,
           CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue((v as! AXValue), .cgPoint, &axPos) {
            let cocoaPoint = CGPoint(x: axPos.x, y: primaryHeight - axPos.y)
            if let onScreen = NSScreen.screens.first(where: { $0.frame.contains(cocoaPoint) }) { target = onScreen }
        }
        let f = target.frame
        let axOriginY = primaryHeight - (f.origin.y + f.height)
        return (CGPoint(x: f.origin.x, y: axOriginY), f.size)
    }
}

/// URL sanitising for the AppleScript string.
enum GestureActionURL {
    static func safe(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let n = t.contains("://") ? t : "https://" + t
        guard let u = URL(string: n), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              u.host != nil else { return nil }
        let abs = u.absoluteString
        return abs.contains("\"") || abs.contains("\\") ? nil : abs
    }
}
