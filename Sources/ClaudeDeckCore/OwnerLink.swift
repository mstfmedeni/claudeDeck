import Foundation

/// A link to something the owner follows: an Owner Inbox message (`m_…`), a decision (`d_…`) or a
/// Portfolio wait (`w_…`).
///
/// URL forms (the host only documents the kind; the id's prefix decides where it opens):
/// - `claudedeck://inbox/m_<id>`
/// - `claudedeck://decision/d_<id>`
/// - `claudedeck://wait/w_<id>`
///
/// Bare ids in inbox and decision texts (`m_d635d7b6c5`, also inside `code`) are made links, and a
/// ⌘-click on one (or on such a URL) in a terminal opens it.
public enum OwnerLink: Equatable, Sendable {
    case inbox(String)
    case decision(String)
    case wait(String)

    public static let scheme = "claudedeck"

    public var id: String {
        switch self {
        case .inbox(let id), .decision(let id), .wait(let id): id
        }
    }

    public var url: URL {
        let host = switch self {
        case .inbox: "inbox"
        case .decision: "decision"
        case .wait: "wait"
        }
        return URL(string: "\(Self.scheme)://\(host)/\(id)")!
    }

    /// The link for an id by its prefix (`m_`, `d_`, `w_`, then letters and digits).
    public init?(id: String) {
        let id = id.lowercased()
        guard id.count > 2, id.count <= 40, id.dropFirst(2).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        switch id.prefix(2) {
        case "m_": self = .inbox(id)
        case "d_": self = .decision(id)
        case "w_": self = .wait(id)
        default: return nil
        }
    }

    /// `claudedeck://inbox|decision|wait/<id>`; nil for any other URL.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let host = url.host()?.lowercased(), ["inbox", "decision", "wait"].contains(host) else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count == 1 else { return nil }
        self.init(id: String(parts[0]))
    }

    /// A word ⌘-clicked in a terminal: a bare id or a `claudedeck://…` link inside it, with
    /// surrounding quotes, brackets and punctuation ignored.
    public init?(word: String) {
        guard let match = Self.matches(in: word).first else { return nil }
        self.init(id: match.id)
    }

    /// An optional `claudedeck://kind/` prefix and the id (capture 1), not inside a longer word.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:claudedeck://(?:inbox|decision|wait)/)?([mdw]_[0-9a-f]{10})(?![A-Za-z0-9_])"#)

    static func matches(in text: String) -> [(range: Range<String.Index>, id: String)] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), let id = Range(match.range(at: 1), in: text) else { return nil }
            return (range, String(text[id]))
        }
    }

    /// `text` with every bare id and `claudedeck://` link made a link (existing links stay).
    public static func linkify(_ text: AttributedString) -> AttributedString {
        let plain = String(text.characters)
        guard plain.contains("_") else { return text }
        var result = text
        for match in matches(in: plain) {
            guard let link = OwnerLink(id: match.id),
                  let lower = AttributedString.Index(match.range.lowerBound, within: result),
                  let upper = AttributedString.Index(match.range.upperBound, within: result) else { continue }
            let span = lower..<upper
            if result[span].runs.contains(where: { $0.link != nil }) { continue }
            result[span].link = link.url
        }
        return result
    }
}
