import Foundation

// The phone as the Mac's trackpad and keyboard (no picture): pointer moves, clicks, scrolls and
// keys travel on the paired, encrypted ClaudeDeck channel (`RemoteMessage.input`), so they work
// wherever the phone reaches the Mac (same network, Tailscale, in-app Tailscale) with no macOS
// login. The Mac posts them as system events (RemoteInputInjector, Accessibility permission).

/// One pointer or keyboard event from the phone.
public enum RemoteInput: Codable, Sendable, Equatable {
    /// Move the pointer by this much (points on the Mac; the phone applies its own speed). With a
    /// button held down (`button(_, down: true)`) this drags.
    case move(dx: Double, dy: Double)
    /// Press or release a button (a drag: down, moves, up).
    case button(RemoteMouseButton, down: Bool)
    /// A whole click; `count` 2 is a double click. `modifiers` held for it (⌘-click, ⇧-click).
    case click(RemoteMouseButton, count: Int, modifiers: RemoteModifiers = [])
    /// Scroll by this many points (positive dy: content moves down, as a finger dragging down).
    case scroll(dx: Double, dy: Double)
    /// Type this text as it is (any language; no key codes involved).
    case text(String)
    /// Press a key with modifiers (shortcuts, arrows, Return…). `key` is a `RemoteKey` name or a
    /// single character ("c" for ⌘C).
    case key(String, modifiers: RemoteModifiers)

    /// Most text one event may carry (the host cuts longer).
    public static let maxText = 2000
    /// Most events one message may carry (the host ignores the rest).
    public static let maxBatch = 200
    /// The largest move or scroll step the host takes (beyond it: cut to this).
    public static let maxDelta = 4000.0

    /// The same event with its numbers and text in range.
    public var clamped: RemoteInput {
        func clamp(_ value: Double) -> Double {
            value.isFinite ? min(max(value, -Self.maxDelta), Self.maxDelta) : 0
        }
        switch self {
        case .move(let dx, let dy): return .move(dx: clamp(dx), dy: clamp(dy))
        case .scroll(let dx, let dy): return .scroll(dx: clamp(dx), dy: clamp(dy))
        case .click(let button, let count, let modifiers): return .click(button, count: min(max(count, 1), 3), modifiers: modifiers)
        case .text(let text): return .text(String(text.prefix(Self.maxText)))
        case .key(let key, let modifiers): return .key(String(key.prefix(32)), modifiers: modifiers)
        case .button: return self
        }
    }
}

public enum RemoteMouseButton: String, Codable, Sendable {
    case left, right
}

/// ⌘⌥⌃⇧ held with a key.
public struct RemoteModifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = RemoteModifiers(rawValue: 1)
    public static let option = RemoteModifiers(rawValue: 2)
    public static let control = RemoteModifiers(rawValue: 4)
    public static let shift = RemoteModifiers(rawValue: 8)
}

/// The touchpad's lit ⌘⌥⌃⇧ as one state: the key row's sticky ones and the Mac keyboard's.
/// The row hides its modifier keys while the Mac keyboard is open, so opening or closing it
/// clears them (nothing stays lit unseen); a key, click or shortcut takes both sets.
public struct TouchpadModifierLatch: Sendable, Equatable {
    /// The key row's lit modifiers.
    public var row: RemoteModifiers = []

    public init() {}

    /// The Mac keyboard opened or closed.
    public mutating func keyboardToggled() { row = [] }

    /// The modifiers for the next key, click or shortcut: the row's, the Mac keyboard's lit ones
    /// (`keyboard`, already taken from it) and any the action holds itself. The row's then clear.
    public mutating func take(keyboard: RemoteModifiers = [], holding own: RemoteModifiers = []) -> RemoteModifiers {
        let all = row.union(keyboard).union(own)
        row = []
        return all
    }
}

/// Named keys (`RemoteInput.key`) and their macOS virtual key codes (ANSI layout).
public enum RemoteKey {
    public static let `return` = "return"
    public static let tab = "tab"
    public static let space = "space"
    public static let delete = "delete"
    public static let forwardDelete = "forwardDelete"
    public static let escape = "escape"
    public static let left = "left"
    public static let right = "right"
    public static let up = "up"
    public static let down = "down"
    public static let home = "home"
    public static let end = "end"
    public static let pageUp = "pageUp"
    public static let pageDown = "pageDown"

    private static let named: [String: UInt16] = [
        `return`: 36, tab: 48, space: 49, delete: 51, escape: 53, forwardDelete: 117,
        left: 123, right: 124, down: 125, up: 126, home: 115, end: 119, pageUp: 116, pageDown: 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    /// Characters by their key on an ANSI keyboard (letters, digits, punctuation), for shortcuts.
    private static let characters: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    /// The key name for an X11 keysym (`TerminalKeys.Keysym`, what the on-screen Mac keyboard
    /// sends); nil: a key the Mac side doesn't take.
    public static func name(forKeysym keysym: UInt32) -> String? {
        typealias K = TerminalKeys.Keysym
        switch keysym {
        case K.returnKey, 0xff8d: return `return`
        case K.tab: return tab
        case K.backSpace: return delete
        case K.forwardDelete: return forwardDelete
        case K.escape: return escape
        case K.left: return left
        case K.right: return right
        case K.up: return up
        case K.down: return down
        case K.home: return home
        case K.end: return end
        case K.pageUp: return pageUp
        case K.pageDown: return pageDown
        case 0x20: return space
        case K.function(1)...K.function(12): return "f\(keysym - K.function(1) + 1)"
        default:
            // Latin-1 keysyms are their character.
            if (0x21...0x7e).contains(keysym), let scalar = Unicode.Scalar(keysym) { return String(Character(scalar)) }
            return nil
        }
    }

    /// The virtual key code for a key name or a single character (nil: no such key).
    public static func code(for key: String) -> UInt16? {
        if let code = named[key] { return code }
        guard key.count == 1, let character = key.lowercased().first else { return nil }
        if character == " " { return named[space] }
        return characters[character]
    }
}
