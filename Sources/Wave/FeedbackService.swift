import AppKit
import Darwin
import WaveCore

@MainActor
final class FeedbackService: NSObject {
    static let shared = FeedbackService()
    static var url: URL {
        var count = 0
        _ = sysctlbyname("hw.model", nil, &count, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(1, count))
        let status = sysctlbyname("hw.model", &bytes, &count, nil, 0)
        let hardware = status == 0 ? String(cString: bytes) : "Unknown Mac"
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Wave"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return FeedbackMessage.url(app: name, version: version, macOS: ProcessInfo.processInfo.operatingSystemVersionString, model: hardware)
    }
    @objc func open(_ sender: Any?) { NSWorkspace.shared.open(Self.url) }
    static func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Send feedback…", action: #selector(open(_:)), keyEquivalent: "")
        item.target = shared; return item
    }
}
