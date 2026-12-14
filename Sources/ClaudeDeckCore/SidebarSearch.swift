import Foundation

/// The sidebar's search field: which sessions and projects match what the owner typed.
/// Every word must appear in the session's name, its project's name, its group's name or its
/// agent's name; case, accents and Turkish dotted/dotless i don't matter.
public enum SidebarSearch {
    public struct Candidate: Sendable, Equatable {
        public var id: UUID
        public var texts: [String]
        public var isOpen: Bool
        public var lastActivity: Date?

        public init(id: UUID, texts: [String], isOpen: Bool, lastActivity: Date?) {
            self.id = id
            self.texts = texts
            self.isOpen = isOpen
            self.lastActivity = lastActivity
        }
    }

    /// Lowercased, without accents; ı and İ read as i.
    public static func fold(_ text: String) -> String {
        text.replacingOccurrences(of: "ı", with: "i").replacingOccurrences(of: "İ", with: "i")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    public static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func matches(_ words: [String], texts: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        let haystack = texts.map(fold)
        return words.allSatisfy { word in haystack.contains { $0.contains(word) } }
    }

    /// The matches: running ones first, then the most recently active.
    public static func results(_ query: String, in candidates: [Candidate]) -> [UUID] {
        let words = words(query)
        return candidates.filter { matches(words, texts: $0.texts) }
            .sorted { a, b in
                if a.isOpen != b.isOpen { return a.isOpen }
                return (a.lastActivity ?? .distantPast) > (b.lastActivity ?? .distantPast)
            }
            .map(\.id)
    }
}
