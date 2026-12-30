import Foundation
import Testing
@testable import ClaudeDeckCore

struct SessionCLIKnownTokensTests {
    private func header(_ token: String) -> String { "Bearer \(token)" }

    /// What a restart does to the book: tokens gone from memory, hashes read back from disk.
    private func relaunched(_ book: SessionCLIBook, alive: Set<UUID>) -> SessionCLIBook {
        var next = SessionCLIBook()
        next.known = SessionCLIKnownTokens.decode(book.known.encoded())
        next.known.keepOnly(alive)
        return next
    }

    @Test func stoppedKeptSessionSurvivesRestart() {
        let kept = UUID(), opened = UUID()
        var book = SessionCLIBook()
        let old = book.token(for: kept, scopes: SessionCLI.fullScopes)
        let watcher = book.token(for: opened, scopes: SessionCLI.openedScopes)
        // The file holds no token, only hashes.
        let file = String(decoding: book.known.encoded(), as: UTF8.self)
        #expect(!file.contains(old) && !file.contains(watcher))
        #expect(file.contains(SessionCLIKnownTokens.hash(old)))

        var after = relaunched(book, alive: [kept, opened])
        #expect(after.grants.isEmpty)
        #expect(after.caller(for: header(old))?.session == kept)
        // Scopes stay as they were given.
        #expect(after.caller(for: header(watcher))?.scopes == SessionCLI.openedScopes)
        // Its next start gets a new token; the old one still works.
        let new = after.token(for: kept, scopes: SessionCLI.fullScopes)
        #expect(new != old)
        #expect(after.caller(for: header(new))?.session == kept)
        #expect(after.caller(for: header(old))?.session == kept)
        #expect(after.caller(for: header("made-up-token-0123456789")) == nil)
    }

    @Test func removedSessionLosesEveryToken() {
        let gone = UUID(), other = UUID()
        var book = SessionCLIBook()
        let first = book.token(for: gone, scopes: SessionCLI.fullScopes)
        var after = relaunched(book, alive: [gone, other])
        let second = after.token(for: gone, scopes: SessionCLI.fullScopes)
        let others = after.token(for: other, scopes: SessionCLI.fullScopes)
        after.forget(gone)
        #expect(after.caller(for: header(first)) == nil && after.caller(for: header(second)) == nil)
        #expect(after.caller(for: header(others))?.session == other)
        #expect(!String(decoding: after.known.encoded(), as: UTF8.self).contains(gone.uuidString))
        // Removed while ClaudeDeck wasn't running: dropped on the next launch.
        let again = relaunched(book, alive: [other])
        #expect(again.caller(for: header(first)) == nil)
        // A 401 is its own exit code.
        guard case .failure(let refusal) = SessionCLI.resolve(
            AgentHTTPRequest(method: "GET", path: "/v1/cli/sessions", query: [:], headers: ["authorization": header(first)], body: Data()),
            book: again) else { Issue.record("removed token passed"); return }
        #expect(refusal.response.status == 401)
        #expect(SessionCLI.exit(status: 401, header: nil) == .unauthorized)
    }

    @Test func keepsTheFiveUsedMostRecently() {
        let id = UUID()
        var known = SessionCLIKnownTokens()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let tokens = (0..<7).map { "token-\($0)-0123456789abcdef" }
        // A daemon keeps using the first token while the session restarts six more times.
        for (day, token) in tokens.enumerated() {
            let now = start.addingTimeInterval(Double(day) * 86400)
            known.touch(tokens[0], for: id, now: now)
            known.remember(token, for: id, scopes: SessionCLI.fullScopes, now: now)
            known = SessionCLIKnownTokens.decode(known.encoded())
        }
        #expect(known.sessions[id]?.count == SessionCLIKnownTokens.limit)
        #expect(known.caller(for: tokens[0])?.session == id)
        #expect(known.caller(for: tokens[1]) == nil && known.caller(for: tokens[2]) == nil)
        for token in tokens.suffix(4) { #expect(known.caller(for: token)?.session == id) }
        // Within the hour a call changes nothing (no write per request).
        let late = start.addingTimeInterval(6 * 86400 + 60)
        let soon = known.touch(tokens[0], for: id, now: late)
        let hourLater = known.touch(tokens[0], for: id, now: late.addingTimeInterval(SessionCLIKnownTokens.touchEvery))
        let stranger = known.touch("made-up-token-0123456789", for: id, now: late.addingTimeInterval(7200))
        #expect(!soon && hourLater && !stranger)
    }

    @Test func adoptedHelperTokenIsRemembered() {
        let id = UUID()
        var book = SessionCLIBook()
        book.adopt("token-from-the-helper-0123456789", for: id, scopes: SessionCLI.fullScopes)
        let after = relaunched(book, alive: [id])
        #expect(after.caller(for: header("token-from-the-helper-0123456789"))?.session == id)
        // The same token again changes nothing (nothing to write).
        var known = book.known
        let changed = known.remember("token-from-the-helper-0123456789", for: id, scopes: SessionCLI.fullScopes)
        #expect(!changed)
    }

    @Test func damagedFileLetsNobodyIn() throws {
        let id = UUID()
        var book = SessionCLIBook()
        let token = book.token(for: id, scopes: SessionCLI.fullScopes)
        let good = book.known.encoded()
        let damaged: [Data?] = [nil, Data(), Data("{".utf8), Data(good.prefix(good.count / 2)), Data([0xff, 0x00, 0x13]),
                                Data(#"{"version":2,"sessions":{}}"#.utf8), Data(#"[1,2,3]"#.utf8)]
        for data in damaged {
            let known = SessionCLIKnownTokens.decode(data)
            #expect(known.sessions.isEmpty)
            #expect(known.caller(for: token) == nil)
        }
        // A bad entry doesn't take the good ones down.
        let mixed = """
        {"version":1,"sessions":{"not-a-uuid":[{"hash":"\(SessionCLIKnownTokens.hash(token))","scopes":["list"],"used":1}],
        "\(id.uuidString)":[{"hash":"short","scopes":["list"],"used":1},{"hash":"\(SessionCLIKnownTokens.hash(token))"},{"hash":"\(SessionCLIKnownTokens.hash(token))","scopes":["list"],"used":1}]}}
        """
        let known = SessionCLIKnownTokens.decode(Data(mixed.utf8))
        #expect(known.sessions.count == 1 && known.sessions[id]?.count == 1)
        #expect(known.caller(for: token)?.scopes == [.list])
    }

    @Test func fileIsPrivateAndRoundTrips() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cli-tokens-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "cli-tokens.json")
        let id = UUID()
        var book = SessionCLIBook()
        let token = book.token(for: id, scopes: SessionCLI.fullScopes)
        try book.known.write(to: url)
        try book.known.write(to: url) // over an existing file
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(SessionCLIKnownTokens.load(from: url).caller(for: token)?.session == id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["cli-tokens.json"])
        #expect(SessionCLIKnownTokens.load(from: folder.appending(path: "missing.json")).sessions.isEmpty)
    }
}
