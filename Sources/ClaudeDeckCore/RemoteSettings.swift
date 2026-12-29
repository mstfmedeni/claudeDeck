import Foundation

/// The Mac's Settings as a paired phone shows them (Settings › Mac › Mac Settings).
///
/// The Mac describes every setting it lets a phone change, already rendered in its own language:
/// categories of sections of items, each with its current value, its label (steppers carry the
/// value in it) and its caption. The phone draws them generically and sends `setSetting(key,
/// value)`; the Mac applies it through the same code as its Settings window and answers with the
/// refreshed form. New settings therefore need no phone update, and an older phone never sends a
/// whole settings object that would wipe fields it doesn't know.
///
/// Secrets (API keys, tokens, passwords, pairing codes) never travel: such rows only say whether
/// one is set. Settings that would cut the phone off or can only be done at the Mac (logins,
/// file pickers) are read-only rows.
public struct RemoteSettingsForm: Codable, Sendable, Equatable {
    public var categories: [RemoteSettingsCategory]

    public init(categories: [RemoteSettingsCategory]) {
        self.categories = categories
    }

    public func category(_ id: String) -> RemoteSettingsCategory? {
        categories.first { $0.id == id }
    }

    /// Every item, in order (lookups and tests).
    public var items: [RemoteSettingItem] {
        categories.flatMap { $0.sections.flatMap(\.items) }
    }

    /// Shows a change right away, before the Mac answers with the refreshed form (which replaces
    /// this; labels that carry the value catch up then).
    public mutating func apply(_ key: String, _ value: RemoteSettingValue) {
        for c in categories.indices {
            for s in categories[c].sections.indices {
                for i in categories[c].sections[s].items.indices where categories[c].sections[s].items[i].id == key {
                    var control = categories[c].sections[s].items[i].control
                    switch (control, value) {
                    case (.toggle, .bool(let on)): control = .toggle(on)
                    case (.stepper(_, let min, let max, let step), .number(let number)):
                        control = .stepper(value: Swift.min(Swift.max(number, min), max), min: min, max: max, step: step)
                    case (.choice(_, let options), .string(let id)): control = .choice(selected: id, options: options)
                    case (.text(_, let placeholder), .string(let text)): control = .text(text, placeholder: placeholder)
                    case (.number(_, let placeholder), .number(let number)): control = .number(number, placeholder: placeholder)
                    default: break
                    }
                    categories[c].sections[s].items[i].control = control
                }
            }
        }
    }
}

/// One entry of the Mac's Settings sidebar (General, Sessions, Agents…).
public struct RemoteSettingsCategory: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// SF Symbol name.
    public var symbol: String
    /// A SwiftUI system color name: gray, blue, green, orange, red, purple, indigo, pink, teal,
    /// mint, cyan, brown.
    public var tint: String
    public var sections: [RemoteSettingsGroup]

    public init(id: String, title: String, symbol: String, tint: String, sections: [RemoteSettingsGroup]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.sections = sections
    }
}

public struct RemoteSettingsGroup: Codable, Sendable, Equatable {
    public var title: String?
    public var footer: String?
    public var items: [RemoteSettingItem]

    public init(title: String?, footer: String? = nil, items: [RemoteSettingItem]) {
        self.title = title
        self.footer = footer
        self.items = items
    }
}

public struct RemoteSettingItem: Codable, Sendable, Equatable, Identifiable {
    /// The key `setSetting` names (unique in the form, e.g. "sessions.resumeOnLaunch").
    public var id: String
    /// The label; a stepper's carries its value ("Compact threshold: 200K tokens").
    public var title: String
    /// Small text under the row.
    public var caption: String?
    public var control: RemoteSettingControl
    /// False: shown dimmed and not sent (it depends on another setting, as on the Mac).
    public var enabled: Bool
    /// `.text` that may run over several lines (an agent's instructions); nil from older Macs.
    public var multiline: Bool?

    public init(id: String, title: String, caption: String? = nil, control: RemoteSettingControl, enabled: Bool = true,
                multiline: Bool? = nil) {
        self.id = id
        self.title = title
        self.caption = caption
        self.control = control
        self.enabled = enabled
        self.multiline = multiline
    }
}

public enum RemoteSettingControl: Codable, Sendable, Equatable {
    /// A switch; sent as `.bool`.
    case toggle(Bool)
    /// − / + buttons; sent as `.number` (the new value, inside min...max).
    case stepper(value: Double, min: Double, max: Double, step: Double)
    /// One of `options`; sent as `.string` (the option's id).
    case choice(selected: String, options: [RemoteSettingOption])
    /// Free text, sent as `.string` when editing ends.
    case text(String, placeholder: String?)
    /// A free number (a port, an amount), sent as `.number` when editing ends.
    case number(Double, placeholder: String?)
    /// A value that can only be read here (`title` on the left, this on the right).
    case info(String)
    /// A button labelled `title`; sent as `.action`. `confirm` is asked first when set.
    case action(destructive: Bool, confirm: String?)
    /// Only `title` as explanatory text (no control).
    case note
}

public struct RemoteSettingOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// What the phone sends for an item.
public enum RemoteSettingValue: Codable, Sendable, Equatable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case action

    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var string: String? { if case .string(let value) = self { value } else { nil } }

    /// A free-text value is cut to this many characters.
    public static let maxText = 4000
}
