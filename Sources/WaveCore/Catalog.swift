import Foundation

/// Every gesture Wave recognizes: the eight built-in static hand poses, plus up to six the user taught.
/// Codable as one string ("point", "custom.<id>") so it can key `GestureMapping`.
public enum GestureKind: Sendable, Hashable, Identifiable, Codable, RawRepresentable {
    case point, peace, fist, thumbUp, thumbDown, three, callMe, openPalm
    /// A gesture the user taught, keyed by its stable id.
    case custom(String)

    /// The built-in gestures, in catalog order. (Custom ones live in the user's list, not here.)
    public static let builtIns: [GestureKind] = [.point, .peace, .fist, .thumbUp, .thumbDown, .three, .callMe, .openPalm]
    public static var allCases: [GestureKind] { builtIns }

    static let customPrefix = "custom."

    public init?(rawValue: String) {
        if rawValue.hasPrefix(Self.customPrefix) {
            let id = String(rawValue.dropFirst(Self.customPrefix.count))
            guard !id.isEmpty else { return nil }
            self = .custom(id)
            return
        }
        switch rawValue {
        case "point": self = .point
        case "peace": self = .peace
        case "fist": self = .fist
        case "thumbUp": self = .thumbUp
        case "thumbDown": self = .thumbDown
        case "three": self = .three
        case "callMe": self = .callMe
        case "openPalm": self = .openPalm
        default: return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .point: return "point"
        case .peace: return "peace"
        case .fist: return "fist"
        case .thumbUp: return "thumbUp"
        case .thumbDown: return "thumbDown"
        case .three: return "three"
        case .callMe: return "callMe"
        case .openPalm: return "openPalm"
        case .custom(let id): return Self.customPrefix + id
        }
    }

    public var id: String { rawValue }
    public var isCustom: Bool { if case .custom = self { return true }; return false }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let k = GestureKind(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown gesture \(raw)"))
        }
        self = k
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// The engine pose this gesture is recognized as.
    public var pose: Pose {
        switch self {
        case .point: return .point
        case .peace: return .peace
        case .three: return .three
        case .callMe: return .callMe
        case .fist: return .fist
        case .thumbUp: return .thumbUp
        case .thumbDown: return .thumbDown
        case .openPalm: return .openPalm
        case .custom(let id): return .custom(id)
        }
    }

    /// Which gesture a given engine event is, for Practice and the mapping.
    public static func kind(for event: GestureEvent) -> GestureKind {
        switch event {
        case .oneFinger: return .point
        case .peace: return .peace
        case .fist: return .fist
        case .thumbUp: return .thumbUp
        case .thumbDown: return .thumbDown
        case .three: return .three
        case .callMe: return .callMe
        case .openPalm: return .openPalm
        case .custom(let id): return .custom(id)
        case .held(let pose, _, _): return kind(for: pose)
        }
    }

    public static func kind(for pose: Pose) -> GestureKind {
        switch pose {
        case .point: return .point
        case .peace: return .peace
        case .three: return .three
        case .callMe: return .callMe
        case .fist: return .fist
        case .thumbUp: return .thumbUp
        case .thumbDown: return .thumbDown
        case .custom(let id): return .custom(id)
        case .openPalm, .none: return .openPalm
        }
    }

    /// The label this gesture's samples carry in a `PoseModel`.
    public var modelLabel: String { rawValue }
}

/// A gesture the user taught Wave (max `CustomGesture.limit`). Its samples live in the `PoseModel`.
public struct CustomGesture: Codable, Equatable, Sendable, Identifiable {
    public static let limit = 6
    public static let emojiChoices = ["⭐️", "🤘", "👌", "🤞", "🫰", "🤟", "🫶", "👊", "🖖", "🤏", "👈", "👉", "🙌", "💪", "🔥", "🎯"]

    public var id: String
    public var name: String
    public var emoji: String
    public init(id: String = String(UUID().uuidString.prefix(8)).lowercased(), name: String, emoji: String) {
        self.id = id; self.name = name; self.emoji = emoji
    }
    public var kind: GestureKind { .custom(id) }

    public var info: GestureInfo {
        GestureInfo(kind: kind, emoji: emoji, symbol: "star.fill", name: name,
                    how: "Your own gesture. Hold it for a moment; lower your hand to go again.",
                    practiceHint: "\(emoji) \(name), hold a moment", custom: true)
    }
}

/// What a pose can do. The payload cases carry their setting.
public enum GestureAction: Codable, Equatable, Sendable {
    case none
    case nextVideo, previousVideo        // Down / Up arrow (Shorts, Reels, Slides, Keynote)
    case nextKey, previousKey            // Right / Left arrow
    case playPause
    case volumeUp, volumeDown
    case scrollUpHeld, scrollDownHeld    // smooth scrolling for as long as the pose is held
    case nextSong, previousSong
    case mute
    case screenshot
    case showDesktop
    case missionControl
    case openWebsite(url: String, fullScreenSafari: Bool)
    case openApp(path: String)

    /// The picker entry for this action, ignoring its payload.
    public var choice: ActionChoice {
        switch self {
        case .none: return .none
        case .nextVideo: return .nextVideo
        case .previousVideo: return .previousVideo
        case .nextKey: return .nextKey
        case .previousKey: return .previousKey
        case .playPause: return .playPause
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .scrollUpHeld: return .scrollUpHeld
        case .scrollDownHeld: return .scrollDownHeld
        case .nextSong: return .nextSong
        case .previousSong: return .previousSong
        case .mute: return .mute
        case .screenshot: return .screenshot
        case .showDesktop: return .showDesktop
        case .missionControl: return .missionControl
        case .openWebsite: return .openWebsite
        case .openApp: return .openApp
        }
    }

    public var isVolume: Bool { self == .volumeUp || self == .volumeDown }
    /// Streams while the pose is held (smooth scrolling).
    public var isHeldScroll: Bool { self == .scrollUpHeld || self == .scrollDownHeld }
    /// +1 = show what's ABOVE (CGEvent wheel delta positive), -1 = show what's below, 0 = not a held scroll.
    public var heldScrollDirection: Double { self == .scrollUpHeld ? 1 : (self == .scrollDownHeld ? -1 : 0) }

    public static let defaultPanicURL = "https://www.google.com"

    /// Short human sentence for the cheat sheet ("Next (↓ arrow)", "Open google.com", ...).
    public var summary: String {
        switch self {
        case .openWebsite(let url, _): return "Open \(GestureAction.siteName(url))"
        case .openApp(let path):
            return path.isEmpty ? "Open an app" : "Open \(((path as NSString).lastPathComponent as NSString).deletingPathExtension)"
        default: return choice.title
        }
    }

    /// Very short name for the pose bubble when it fires ("Next", "Play / Pause", "Scroll ↓").
    public var shortName: String {
        switch self {
        case .none: return ""
        case .nextVideo: return "Next"
        case .previousVideo: return "Previous"
        case .nextKey: return "Right →"
        case .previousKey: return "← Left"
        case .playPause: return "Play / Pause"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .scrollUpHeld: return "Scroll ↑"
        case .scrollDownHeld: return "Scroll ↓"
        case .nextSong: return "Next song"
        case .previousSong: return "Previous song"
        case .mute: return "Mute"
        case .screenshot: return "Screenshot"
        case .showDesktop: return "Show desktop"
        case .missionControl: return "Mission Control"
        case .openWebsite(let url, _):
            let n = GestureAction.siteName(url)
            return n
        case .openApp: return summary.replacingOccurrences(of: "Open ", with: "")
        }
    }

    public static func siteName(_ url: String) -> String {
        let host = URL(string: normalizedURL(url))?.host ?? url
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Adds https:// when the user typed just "example.com".
    public static func normalizedURL(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return t }
        return t.contains("://") ? t : "https://" + t
    }
}

/// Entries in the action dropdown (discrete actions only).
public enum ActionChoice: String, CaseIterable, Sendable, Identifiable {
    case nextVideo, previousVideo, nextKey, previousKey, playPause, nextSong, previousSong
    case scrollUpHeld, scrollDownHeld, volumeUp, volumeDown, mute, screenshot, showDesktop, missionControl
    case openWebsite, openApp, none
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nextVideo: return "Next (↓ arrow)"
        case .previousVideo: return "Previous (↑ arrow)"
        case .nextKey: return "Right arrow (→)"
        case .previousKey: return "Left arrow (←)"
        case .playPause: return "Play / Pause"
        case .nextSong: return "Next song"
        case .previousSong: return "Previous song"
        case .scrollUpHeld: return "Scroll up (while held)"
        case .scrollDownHeld: return "Scroll down (while held)"
        case .volumeUp: return "Volume up"
        case .volumeDown: return "Volume down"
        case .mute: return "Mute"
        case .screenshot: return "Screenshot"
        case .showDesktop: return "Show desktop"
        case .missionControl: return "Mission Control"
        case .openWebsite: return "Open website…"
        case .openApp: return "Open app…"
        case .none: return "Do nothing"
        }
    }

    /// A fresh action for this choice (payloads start empty / default).
    public var defaultAction: GestureAction {
        switch self {
        case .nextVideo: return .nextVideo
        case .previousVideo: return .previousVideo
        case .nextKey: return .nextKey
        case .previousKey: return .previousKey
        case .playPause: return .playPause
        case .nextSong: return .nextSong
        case .previousSong: return .previousSong
        case .scrollUpHeld: return .scrollUpHeld
        case .scrollDownHeld: return .scrollDownHeld
        case .volumeUp: return .volumeUp
        case .volumeDown: return .volumeDown
        case .mute: return .mute
        case .screenshot: return .screenshot
        case .showDesktop: return .showDesktop
        case .missionControl: return .missionControl
        case .openWebsite: return .openWebsite(url: GestureAction.defaultPanicURL, fullScreenSafari: true)
        case .openApp: return .openApp(path: "")
        case .none: return .none
        }
    }

    /// Every pose offers the same discrete actions.
    public static func choices(for kind: GestureKind) -> [ActionChoice] { allCases }
}

/// pose -> action, persisted as JSON.
public struct GestureMapping: Codable, Equatable, Sendable {
    private var table: [String: GestureAction]

    public init(_ table: [GestureKind: GestureAction] = [:]) {
        self.table = Dictionary(uniqueKeysWithValues: table.map { ($0.key.rawValue, $0.value) })
    }

    public static let defaults = GestureMapping([
        .point: .nextVideo,
        .peace: .nextSong,
        .fist: .playPause,
        .thumbUp: .scrollUpHeld,
        .thumbDown: .scrollDownHeld,
        .openPalm: .openWebsite(url: GestureAction.defaultPanicURL, fullScreenSafari: true),
        .three: .none,
        .callMe: .none,
    ])

    public subscript(kind: GestureKind) -> GestureAction {
        get { table[kind.rawValue] ?? GestureMapping.defaults.table[kind.rawValue] ?? .none }
        set { table[kind.rawValue] = newValue }
    }

    public func isActive(_ kind: GestureKind) -> Bool { self[kind] != .none }
    public mutating func remove(_ kind: GestureKind) { table[kind.rawValue] = nil }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decoded(_ data: Data?) -> GestureMapping {
        guard let data, let m = try? JSONDecoder().decode(GestureMapping.self, from: data) else { return .defaults }
        return m
    }

    /// HUD text for a pose's current action (volume is drawn as a bar by the app instead).
    public func hudText(_ kind: GestureKind) -> String {
        let a = self[kind]
        switch a {
        case .nextVideo: return "⏭ Next"
        case .previousVideo: return "⏮ Previous"
        case .nextKey: return "→ Next"
        case .previousKey: return "← Back"
        case .playPause: return "⏯ Play/Pause"
        case .scrollUpHeld: return "⬆ Scrolling up"
        case .scrollDownHeld: return "⬇ Scrolling down"
        case .volumeUp: return "🔊 Volume up"
        case .volumeDown: return "🔉 Volume down"
        case .nextSong: return "⏭ Next song"
        case .previousSong: return "⏮ Previous song"
        case .mute: return "🔇 Mute"
        case .screenshot: return "📸 Screenshot"
        case .showDesktop: return "🖥 Show desktop"
        case .missionControl: return "Mission Control"
        case .openWebsite(let url, _):
            let n = GestureAction.siteName(url)
            return (kind == .openPalm ? "🚨 " : "🌐 ") + n
        case .openApp: return "🚀 " + a.summary
        case .none: return ""
        }
    }
}

public struct GestureInfo: Sendable, Identifiable {
    public let kind: GestureKind
    public let emoji: String
    public let symbol: String      // SF Symbol name
    public let name: String        // the gesture
    public let how: String         // how to do it, plain words
    public let practiceHint: String
    /// A gesture the user taught (shown with its emoji, never an SF Symbol).
    public var custom = false
    public var id: String { kind.rawValue }

    public init(kind: GestureKind, emoji: String, symbol: String, name: String, how: String, practiceHint: String,
                custom: Bool = false) {
        self.kind = kind; self.emoji = emoji; self.symbol = symbol; self.name = name
        self.how = how; self.practiceHint = practiceHint; self.custom = custom
    }
}

/// Single source of truth for "what gestures exist and how you do them". The Gestures cheat
/// sheet, onboarding and Practice all read this plus the user's `GestureMapping`.
public enum GestureCatalog {
    public static let all: [GestureInfo] = [
        GestureInfo(kind: .point, emoji: "☝️", symbol: "hand.point.up.left.fill", name: "One finger up",
                    how: "Raise just your index finger and hold it a moment. Drop it to go again.",
                    practiceHint: "Raise one finger, hold a moment"),
        GestureInfo(kind: .peace, emoji: "✌️", symbol: "hand.peace.fill", name: "Peace sign",
                    how: "Two fingers up, hold for a moment. Lower and raise it to do it again.",
                    practiceHint: "Peace sign, hold a moment"),
        GestureInfo(kind: .fist, emoji: "✊", symbol: "hand.raised.fingers.spread.fill", name: "Fist",
                    how: "Make a fist and hold it for a moment.",
                    practiceHint: "Make a fist, hold a moment"),
        GestureInfo(kind: .thumbUp, emoji: "👍", symbol: "hand.thumbsup.fill", name: "Thumbs up",
                    how: "Thumbs up and hold. Keeps going while you hold it.",
                    practiceHint: "Thumbs up, hold it"),
        GestureInfo(kind: .thumbDown, emoji: "👎", symbol: "hand.thumbsdown.fill", name: "Thumbs down",
                    how: "Thumbs down and hold. Keeps going while you hold it.",
                    practiceHint: "Thumbs down, hold it"),
        GestureInfo(kind: .three, emoji: "3️⃣", symbol: "3.circle.fill", name: "Three fingers",
                    how: "Index, middle and ring fingers up. Hold a moment. Does nothing until you pick an action in Settings.",
                    practiceHint: "Three fingers up, hold a moment"),
        GestureInfo(kind: .callMe, emoji: "🤙", symbol: "phone.fill", name: "Call me",
                    how: "Thumb and pinky out, other three fingers curled. Does nothing until you pick an action in Settings.",
                    practiceHint: "🤙 thumb and pinky out, hold a moment"),
        GestureInfo(kind: .openPalm, emoji: "🖐️", symbol: "hand.raised.fill", name: "Open palm",
                    how: "All five fingers spread, held steady for about a second. A ring fills so you can lower your hand to cancel.",
                    practiceHint: "Open palm, hold steady"),
    ]

    /// Built-ins, then the user's own gestures.
    public static func all(custom: [CustomGesture]) -> [GestureInfo] { all + custom.map(\.info) }

    /// Info for a built-in gesture (or a custom one found in `custom`).
    public static func info(_ kind: GestureKind, custom: [CustomGesture] = []) -> GestureInfo {
        all(custom: custom).first { $0.kind == kind } ?? all[0]
    }

    /// The gestures worth showing right now (ones set to "Do nothing" are hidden from Practice).
    public static func active(_ mapping: GestureMapping, custom: [CustomGesture] = []) -> [GestureInfo] {
        all(custom: custom).filter { mapping.isActive($0.kind) }
    }

    public static let hotkeyTitle = "Turn \(Brand.name) on or off"
    public static let hotkeyHow = "Press \(Brand.hotkeyGlyphs) on your keyboard, any time."
}
