import AppKit
import Sparkle

/// Sparkle owns scheduling, permission prompts, signature verification and installation.
@MainActor
final class UpdateService: NSObject {
    static let shared = UpdateService()
    let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        item.target = controller
        return item
    }
    func check() { controller.checkForUpdates(nil) }
}

/// Explicitly opted-in, isolated bundle-only QA mode. No camera, application data or clock starts.
/// Release bundles never contain these proof-only Info.plist keys.
@MainActor
final class UpdateProof {
    private static var window: NSWindow?
    static func runIfRequested() -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "UpdaterProofMode") as? Bool == true else { return false }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let main = NSMenu()
        let root = NSMenuItem(); let menu = NSMenu(title: name)
        menu.addItem(UpdateService.shared.menuItem())
        menu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        root.submenu = menu; main.addItem(root); app.mainMenu = main
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        let title = NSTextField(labelWithString: "\(name) \(version) (\(build))")
        title.font = .boldSystemFont(ofSize: 24); title.frame = NSRect(x: 24, y: 134, width: 412, height: 38)
        let note = NSTextField(labelWithString: "Updater proof only — no camera or session started.")
        note.frame = NSRect(x: 24, y: 94, width: 412, height: 24)
        let button = NSButton(title: "Check for Updates…", target: UpdateService.shared.controller, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)))
        button.bezelStyle = .rounded; button.frame = NSRect(x: 24, y: 32, width: 220, height: 36)
        view.addSubview(title); view.addSubview(note); view.addSubview(button)
        let w = NSWindow(contentRect: view.bounds, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "\(name) updater proof"; w.contentView = view; w.isReleasedWhenClosed = false
        w.center(); window = w; w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
        if let path = Bundle.main.object(forInfoDictionaryKey: "UpdaterProofLog") as? String {
            let entry: [String: Any] = ["event":"launched", "app":name, "version":version, "build":build, "pid":ProcessInfo.processInfo.processIdentifier, "bundle":Bundle.main.bundlePath, "at":ISO8601DateFormatter().string(from: Date())]
            if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) {
                let line = data + Data([10])
                if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) { h.seekToEndOfFile(); h.write(line); try? h.close() }
                else { try? line.write(to: URL(fileURLWithPath: path), options: .atomic) }
            }
        }
        app.run()
        return true
    }
}
