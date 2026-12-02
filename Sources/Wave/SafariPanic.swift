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
@MainActor
enum SafariPanic {
    enum Outcome { case openedFullScreenRequest, openedPlain, deniedFellBack, failed }

    @discardableResult
    static func open(urlString: String, fullScreen: Bool) async -> Outcome {
        let normalized = GestureActionURL.safe(urlString)
        guard let normalized, let url = URL(string: normalized) else { return .failed }

        let before = windowList()
        var outcome: Outcome = .openedPlain

        let script = """
        tell application "Safari"
            activate
            make new document with properties {URL:"\(normalized)"}
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err {
            // Not allowed (-1743) or anything else: still get the page up in Safari, and tell the user why.
            let code = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            await openViaWorkspace(url)
            outcome = (code == -1743) ? .deniedFellBack : .failed
        }

        guard fullScreen, AXIsProcessTrusted() else { return outcome }
        // Wait (up to ~2 s) for the new window to appear, then put it into full screen.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SafariAutomation.bundleID).first else { continue }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            if let win = newWindow(in: ax, before: before) {
                if isFullScreen(win) { return .openedFullScreenRequest }
                let r = AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, kCFBooleanTrue)
                if r == .success { return .openedFullScreenRequest }
                // Attribute refused: fall back to the keyboard shortcut (Control+Command+F) aimed at Safari.
                sendFullScreenShortcut(pid: app.processIdentifier)
                return .openedFullScreenRequest
            }
        }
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
