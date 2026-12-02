import AppKit
import CoreGraphics
import ApplicationServices
import WaveCore

/// Turns gesture events into real keys / scrolls / clicks. Needs Accessibility permission.
/// Thread-safe in practice: only ever driven from the tracker queue (CGEvent posting is thread-safe).
final class InputInjector: @unchecked Sendable {
    private var scrollRemainder = 0.0

    var isTrusted: Bool { AXIsProcessTrusted() }

    func arrowKey(right: Bool) { arrow(right ? 124 : 123) }

    /// 123 left, 124 right, 125 down, 126 up.
    func arrow(_ code: CGKeyCode) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Scroll-wheel pixels. `dy` > 0 shows what is ABOVE (content moves down), < 0 shows what is below.
    /// Synthetic wheel events are applied as posted, so thumbs-up always reveals the content above,
    /// whatever the natural-scrolling setting. "Reverse scroll direction" in Settings is the escape hatch.
    func scroll(dy: Double) {
        let reverse = UserDefaults.standard.bool(forKey: "reverseScroll")
        scrollRemainder += reverse ? -dy : dy
        let whole = scrollRemainder.rounded(.towardZero)
        guard whole != 0 else { return }
        scrollRemainder -= whole
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                        wheel1: Int32(whole), wheel2: 0, wheel3: 0)
        e?.post(tap: .cghidEventTap)
    }

    func perform(_ a: GestureAction) {
        switch a {
        case .nextKey: arrowKey(right: true)
        case .previousKey: arrowKey(right: false)
        case .nextVideo: arrow(125)          // Down: next Short / Reel
        case .previousVideo: arrow(126)      // Up
        case .playPause: playPause()
        case .volumeUp: volume(up: true)
        case .volumeDown: volume(up: false)
        case .nextSong: mediaKey(17)          // NX_KEYTYPE_NEXT
        case .previousSong: mediaKey(18)      // NX_KEYTYPE_PREVIOUS
        case .mute: mediaKey(7)               // NX_KEYTYPE_MUTE
        case .screenshot: keyCombo(20, [.maskCommand, .maskShift])      // Cmd+Shift+3
        case .showDesktop: keyCombo(103, [.maskSecondaryFn])            // F11
        default: break
        }
    }

    func keyCombo(_ code: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Media play/pause (NX_KEYTYPE_PLAY = 16).
    func playPause() { mediaKey(16) }
    /// NX_KEYTYPE_SOUND_UP = 0, NX_KEYTYPE_SOUND_DOWN = 1.
    func volume(up: Bool) { mediaKey(up ? 0 : 1) }

    /// Media keys are system-defined events (subtype 8) with the key code in data1.
    func mediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                               windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
