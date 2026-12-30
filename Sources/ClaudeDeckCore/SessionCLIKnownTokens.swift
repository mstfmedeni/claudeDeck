import CryptoKit
import Foundation

/// The `claudedeck` tokens ClaudeDeck still accepts after it restarts: only their SHA-256, per
/// session, with the scopes each was given. Nothing here can be presented as a token; it only lets
/// ClaudeDeck recognise one a detached script still holds (a watcher a session started and left
/// running). A session keeps the `limit` tokens used most recently; removing it drops all of them. A damaged or
/// unreadable file counts as empty: no old token is accepted, nothing crashes.
public struct SessionCLIKnownTokens: Sendable, Equatable {
    public struct Known: Codable, Sendable, Equatable {
        /// Lowercase hex SHA-256 of the token.
        public var hash: String
        public var scopes: Set<SessionCLI.Scope>
        /// Given, or last presented (to the hour, so a busy script doesn't rewrite the file).
        public var used: Date
    }

    /// Tokens kept per session: a kept session gets a new one at each start after a restart. The
    /// one used longest ago goes first, so a script that keeps calling never ages out.
    public static let limit = 5
    /// How stale `used` may get before a call refreshes it.
    public static let touchEvery: TimeInterval = 3600

    public private(set) var sessions: [UUID: [Known]] = [:]

    public init() {}

    public static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Adds the token (or updates its scopes), keeping at most `limit`: the least recently used
    /// goes. Returns whether anything changed.
    @discardableResult
    public mutating func remember(_ token: String, for session: UUID, scopes: Set<SessionCLI.Scope>, now: Date = Date()) -> Bool {
        let hash = Self.hash(token)
        var list = sessions[session] ?? []
        if let index = list.firstIndex(where: { $0.hash == hash }) {
            guard list[index].scopes != scopes else { return false }
            list[index].scopes = scopes
        } else {
            list.append(Known(hash: hash, scopes: scopes, used: now))
            while list.count > Self.limit {
                // The new one never goes (its `used` is now, and ties keep the later entry).
                guard let oldest = list.indices.dropLast().min(by: { list[$0].used < list[$1].used }) else { break }
                list.remove(at: oldest)
            }
        }
        sessions[session] = list
        return true
    }

    /// The token was just presented: its `used` moves forward when it is older than `touchEvery`.
    /// Returns whether anything changed (then the file is written).
    @discardableResult
    public mutating func touch(_ token: String, for session: UUID, now: Date = Date()) -> Bool {
        let hash = Self.hash(token)
        guard var list = sessions[session], let index = list.firstIndex(where: { $0.hash == hash }),
              now.timeIntervalSince(list[index].used) >= Self.touchEvery else { return false }
        list[index].used = now
        sessions[session] = list
        return true
    }

    @discardableResult
    public mutating func forget(_ session: UUID) -> Bool {
        sessions.removeValue(forKey: session) != nil
    }

    /// Sessions no longer in the deck (removed while ClaudeDeck wasn't running) lose theirs.
    @discardableResult
    public mutating func keepOnly(_ alive: Set<UUID>) -> Bool {
        let before = sessions.count
        sessions = sessions.filter { alive.contains($0.key) }
        return sessions.count != before
    }

    /// Whose token this is, compared in constant time per stored hash.
    public func caller(for token: String) -> (session: UUID, scopes: Set<SessionCLI.Scope>)? {
        let hash = Self.hash(token)
        var found: (UUID, Set<SessionCLI.Scope>)?
        for (session, list) in sessions {
            for known in list where AgentBearer.matches(hash, expected: known.hash) { found = (session, known.scopes) }
        }
        return found
    }

    // MARK: File

    private struct File: Codable {
        var version: Int
        var sessions: [String: [Entry]]
    }

    /// One stored token; one that doesn't decode is nil instead of failing the whole file.
    private struct Entry: Codable {
        var known: Known?
        init(_ known: Known) { self.known = known }
        init(from decoder: Decoder) throws { known = try? Known(from: decoder) }
        func encode(to encoder: Encoder) throws { try known?.encode(to: encoder) }
    }

    public func encoded() -> Data {
        let file = File(version: 1, sessions: Dictionary(uniqueKeysWithValues: sessions.map { ($0.key.uuidString, $0.value.map(Entry.init)) }))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(file)) ?? Data()
    }

    /// Anything that doesn't decode as a whole is empty; entries with a bad id or hash are dropped.
    public static func decode(_ data: Data?) -> SessionCLIKnownTokens {
        var out = SessionCLIKnownTokens()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data, let file = try? decoder.decode(File.self, from: data), file.version == 1 else { return out }
        for (key, list) in file.sessions {
            guard let id = UUID(uuidString: key) else { continue }
            let valid = list.compactMap(\.known).filter { $0.hash.count == 64 && $0.hash.allSatisfy { $0.isHexDigit && !$0.isUppercase } }
            if !valid.isEmpty { out.sessions[id] = Array(valid.sorted { $0.used < $1.used }.suffix(limit)) }
        }
        return out
    }

    public static func load(from url: URL) -> SessionCLIKnownTokens {
        decode(try? Data(contentsOf: url))
    }

    /// Written to a 0600 file beside it, then renamed over it, so it is never readable by others
    /// and never half-written.
    public func write(to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: encoded(), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
