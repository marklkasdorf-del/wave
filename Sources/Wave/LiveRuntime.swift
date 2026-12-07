import Foundation
import CoreMedia
import WaveCore

/// What the tracker thread needs to know to act on a gesture without touching the main thread.
struct LiveSnapshot: Sendable {
    var mapping = GestureMapping.defaults
    var isOn = true
    var suppress = false          // Practice / onboarding: show, don't do
    var trusted = false           // Accessibility granted
    var timing = false
}

final class LiveSettings: @unchecked Sendable {
    private let lock = NSLock()
    private var snap = LiveSnapshot()
    func get() -> LiveSnapshot { lock.lock(); defer { lock.unlock() }; return snap }
    func set(_ s: LiveSnapshot) { lock.lock(); snap = s; lock.unlock() }
}

/// What the fast path did with one event, for the UI to report.
struct FastResult: Sendable {
    var event: GestureEvent
    var latencyMs: Double?        // capture -> injected, when we injected
    var needsAccessibility = false
}

enum FastPath {
    static func hostNow() -> TimeInterval { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }

    /// Runs ON THE TRACKER QUEUE: maps the event to its action and injects it right away.
    static func run(_ events: [GestureEvent], captureTime: TimeInterval, snap: LiveSnapshot,
                    injector: InputInjector) -> [FastResult] {
        events.map { e in
            var r = FastResult(event: e)
            let kind = GestureKind.kind(for: e)
            let action = snap.mapping[kind]
            guard action != .none, snap.isOn, !snap.suppress else { return r }
            if case .thumbUp(let rep) = e, rep, !action.isVolume { return r }
            if case .thumbDown(let rep) = e, rep, !action.isVolume { return r }

            switch (e, action) {
            case (.held(_, let since, let dt), .scrollUpHeld), (.held(_, let since, let dt), .scrollDownHeld):
                guard snap.trusted else { r.needsAccessibility = true; return r }
                injector.scroll(dy: GestureEngine.heldScrollSpeed(since: since) * dt * action.heldScrollDirection)
            case (.held, _):
                return r                                   // only held-scroll actions stream
            case (_, .scrollUpHeld), (_, .scrollDownHeld), (_, .openWebsite), (_, .openApp), (_, .missionControl), (_, .none):
                return r                                   // streamed, or handled on the main thread
            default:
                guard snap.trusted else { r.needsAccessibility = true; return r }
                injector.perform(action)
            }
            r.latencyMs = (hostNow() - captureTime) * 1000
            return r
        }
    }
}

/// ~/Library/Logs/Wave.log. Gesture-latency lines are only written while "Show timing" is on;
/// PANIC lines (SafariPanic, the open-palm panic site) are always written, Show timing or not.
final class TimingLog: @unchecked Sendable {
    /// Shared so PANIC lines (SafariPanic) and gesture-latency lines (AppController) interleave
    /// into the same file through one serial queue instead of two.
    static let shared = TimingLog()
    private let queue = DispatchQueue(label: "wave.timinglog", qos: .utility)
    private let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Wave.log")

    func write(_ line: String) {
        queue.async {
            let stamp = ISO8601DateFormatter().string(from: Date())
            let data = Data("\(stamp) \(line)\n".utf8)
            if let h = try? FileHandle(forWritingTo: self.url) {
                _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close()
            } else {
                try? FileManager.default.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: self.url)
            }
        }
    }
}
