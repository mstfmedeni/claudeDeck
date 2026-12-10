import Foundation
import Testing
@testable import ClaudeDeckCore

/// The Owner Inbox (OwnerInbox.swift): the model, the store, pruning, the text sessions get,
/// reading a finished turn, the timeline, and its routes.
@Suite struct OwnerInboxTests {
    private func message(_ id: String = OwnerInbox.newID(), kind: InboxMessage.Kind = .post, project: String = "shop",
                         needsAction: Bool = false, at: Date = Date()) -> InboxMessage {
        InboxMessage(id: id, kind: kind, sessionID: UUID(), session: "api", projectID: UUID(), project: project,
                     title: "Release 1.2 ready", body: "Run `./release.sh`", needsAction: needsAction, createdAt: at)
    }

    @Test func ids() {
        let id = OwnerInbox.newID()
        #expect(id.hasPrefix("m_") && id.count == 12 && OwnerInbox.isValidID(id))
        #expect(OwnerInbox.newID() != id)
        #expect(OwnerInbox.newReplyID().hasPrefix("r_"))
        #expect(!OwnerInbox.isValidID("m_") && !OwnerInbox.isValidID("d_abc") && !OwnerInbox.isValidID("m_ab/c") && !OwnerInbox.isValidID("m_a b"))
    }

    @Test func validation() throws {
        let ok = try OwnerInbox.validate(title: "  Sürüm\n 1.2 hazır ", body: "\n**body**\n", ref: " d_0123456789 ").get()
        #expect(ok.title == "Sürüm 1.2 hazır" && ok.body == "**body**" && ok.ref == "d_0123456789")
        #expect(try OwnerInbox.validate(title: "t", body: "", ref: "m_abc").get().ref == "m_abc")
        #expect(try OwnerInbox.validate(title: "t", body: "", ref: "").get().ref == nil)
        func refused(_ title: String, _ body: String = "", _ ref: String = "") -> String? {
            if case .failure(let refusal) = OwnerInbox.validate(title: title, body: body, ref: ref) { return refusal.code }
            return nil
        }
        #expect(refused("  \n ") == "bad_request")
        #expect(refused(String(repeating: "x", count: OwnerInbox.maxTitle + 1)) == "too_long")
        #expect(refused(String(repeating: "x", count: OwnerInbox.maxTitle)) == nil)
        // The body is capped in bytes: Turkish letters take two.
        #expect(refused("t", String(repeating: "ş", count: OwnerInbox.maxBodyBytes / 2 + 1)) == "too_long")
        #expect(refused("t", String(repeating: "s", count: OwnerInbox.maxBodyBytes)) == nil)
        #expect(refused("t", "", "x_1") == "bad_ref")
        #expect(refused("t", "", "d_") == "bad_ref")
        #expect(refused("t", "", "m_a/b") == "bad_ref")
    }

    @Test func replyAndMessageText() {
        let reply = OwnerInbox.replyText(id: "m_0123456789", title: "Release \"1.2\"\nready]", text: "  evet, yayınla\nşimdi \n")
        #expect(reply == "[Owner reply to m_0123456789 \"Release '1.2' ready]\"]\nevet, yayınla\nşimdi")
        #expect(OwnerInbox.messageID(inPrompt: reply) == "m_0123456789")
        let owner = OwnerInbox.ownerMessageText(id: "m_abcdefabcd", text: "Durum ne?")
        #expect(owner == "[Owner message m_abcdefabcd]\nDurum ne?")
        #expect(OwnerInbox.messageID(inPrompt: owner) == "m_abcdefabcd")
        // Pasted into a terminal (bracketed paste mark in front).
        #expect(OwnerInbox.messageID(inPrompt: "\u{1b}[200~" + owner) == "m_abcdefabcd")
        #expect(OwnerInbox.messageID(inPrompt: "[ClaudeDeck decision d_1] x") == nil)
        #expect(OwnerInbox.messageID(inPrompt: "[Owner message nope]") == nil)
        // A long title is cut on the first line.
        let long = OwnerInbox.replyText(id: "m_0123456789", title: String(repeating: "a", count: 300), text: "x")
        #expect(long.split(separator: "\n")[0].count < 160)
        #expect(OwnerInbox.cleanReply("  ") == nil && OwnerInbox.cleanReply(" hi ") == "hi")
        #expect(OwnerInbox.cleanReply(String(repeating: "x", count: OwnerInbox.maxReply + 1)) == nil)
    }

    @Test func titles() {
        #expect(OwnerInbox.title(from: "\n\n## Deploy done\nmore") == "Deploy done")
        #expect(OwnerInbox.title(from: String(repeating: "x", count: 500)).count == OwnerInbox.maxTitle)
        #expect(OwnerInbox.title(from: "") == "")
    }

    @Test func ownerTurns() {
        #expect(OwnerInbox.isOwnerTurn(prompt: "fix the build", agentKeys: []))
        #expect(!OwnerInbox.isOwnerTurn(prompt: "[ClaudeDeck decision d_1] The owner answered", agentKeys: []))
        #expect(!OwnerInbox.isOwnerTurn(prompt: "  ", agentKeys: []))
        #expect(!OwnerInbox.isOwnerTurn(prompt: "<command-name>/compact</command-name>", agentKeys: []))
        // Typed by another session (`claudedeck send`): remembered by its folded start.
        #expect(!OwnerInbox.isOwnerTurn(prompt: "run   the tests\nplease", agentKeys: [OwnerInbox.promptKey("run the tests please")]))
        #expect(!OwnerInbox.isOwnerTurn(prompt: "Continue where you left off.", agentKeys: [], systemTexts: ["Continue where you left off."]))
        #expect(OwnerInbox.isOwnerTurn(prompt: "something else", agentKeys: ["run the tests"]))
    }

    @Test func lastTurn() {
        let entries = [
            ChatEntry(id: "u1", kind: .user, text: "old"),
            ChatEntry(id: "a1", kind: .assistant, text: "old answer"),
            ChatEntry(id: "u2", kind: .user, text: "[Owner message m_0123456789]\nDurum?"),
            ChatEntry(id: "a2", kind: .assistant, text: "Bakıyorum"),
            ChatEntry(id: "t1", kind: .tool, text: "Bash: ls"),
            ChatEntry(id: "a3", kind: .assistant, text: "  Hepsi tamam.  "),
            ChatEntry(id: "a4", kind: .assistant, text: " "),
        ]
        let turn = OwnerInbox.lastTurn(in: entries)
        #expect(turn == OwnerInbox.Turn(promptID: "u2", prompt: "[Owner message m_0123456789]\nDurum?", answer: "Hepsi tamam."))
        // Still working: the last prompt has no text answer yet.
        #expect(OwnerInbox.lastTurn(in: entries + [ChatEntry(id: "u3", kind: .user, text: "next")]) == nil)
        #expect(OwnerInbox.lastTurn(in: []) == nil)
    }

    @Test func storeAndThread() throws {
        var book = InboxBook()
        let posted = message("m_0000000001", needsAction: true)
        book.add(posted)
        #expect(book.message("M_0000000001") != nil && book.unreadOpenCount == 1 && book.openCount == 1)
        let reply = InboxReply(from: .owner, text: "evet")
        book.addReply(posted.id, reply)
        book.setDelivery(posted.id, reply: reply.id, "queued")
        #expect(book.pendingReply(posted.id)?.id == reply.id)
        #expect(book.unansweredOwnerReply(posted.id)?.id == reply.id)
        book.setDelivery(posted.id, reply: reply.id, "delivered")
        #expect(book.pendingReply(posted.id) == nil)
        book.markSeen(until: Date().addingTimeInterval(1))
        #expect(book.message(posted.id)?.read == true && book.unreadOpenCount == 0 && book.openCount == 1)
        // The session's answer: unread again, and nothing left unanswered.
        book.addReply(posted.id, InboxReply(from: .session, text: "yayınlandı", answers: reply.id))
        #expect(book.message(posted.id)?.read == false && book.unansweredOwnerReply(posted.id) == nil)
        #expect(book.setDone(posted.id, true)?.done == true && book.openCount == 0 && book.message(posted.id)?.read == true)
        #expect(book.setDone("m_nope", true) == nil)
        // The owner's own message keeps its delivery on itself.
        var owner = message("m_0000000002", kind: .owner)
        owner.body = "Durum?"
        book.add(owner)
        book.setDelivery(owner.id, reply: nil, "queued")
        #expect(book.message(owner.id)?.delivery == "queued" && book.message(owner.id)?.read == true)

        // Round trip, every key there.
        book.mirrored = [UUID()]
        let data = try JSONEncoder().encode(book)
        let back = try JSONDecoder().decode(InboxBook.self, from: data)
        #expect(back == book)
        let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(posted)) as? [String: Any])
        for key in ["id", "createdAt", "kind", "sessionId", "session", "projectId", "project", "title", "body", "needsAction", "ref",
                    "read", "done", "doneAt", "noteId", "delivery", "replies"] {
            #expect(object.keys.contains(key), "missing \(key)")
        }
        // Tolerant: an unknown kind and missing keys.
        let odd = try JSONDecoder().decode(InboxMessage.self, from: Data(#"{"id":"m_1","kind":"later"}"#.utf8))
        #expect(odd.kind == .post && odd.replies.isEmpty && !odd.done)
        #expect(try JSONDecoder().decode(InboxBook.self, from: Data("{}".utf8)).messages.isEmpty)
    }

    @Test func listing() {
        var book = InboxBook()
        let now = Date()
        book.add(message("m_0000000001", project: "shop", needsAction: true, at: now.addingTimeInterval(-30)))
        book.add(message("m_0000000002", project: "blog", at: now.addingTimeInterval(-20)))
        book.add(message("m_0000000003", project: "Shop", at: now.addingTimeInterval(-10)))
        book.setDone("m_0000000003", true)
        #expect(book.list().map(\.id) == ["m_0000000002", "m_0000000001"])
        #expect(book.list(all: true).map(\.id) == ["m_0000000003", "m_0000000002", "m_0000000001"])
        #expect(book.list(project: "SHOP", all: true).map(\.id) == ["m_0000000003", "m_0000000001"])
        #expect(book.list(needsAction: true).map(\.id) == ["m_0000000001"])
        book.setRead("m_0000000002", true)
        #expect(book.list(unread: true).map(\.id) == ["m_0000000001"])
        let text = OwnerInbox.listText(book.list(all: true), now: now)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 4 && lines[0].hasPrefix("ID") && lines[0].contains("TIME") && lines[0].contains("FLAGS") && lines[0].hasSuffix("TITLE"))
        #expect(lines[1].contains("m_0000000003") && lines[1].contains("✓"))
        #expect(lines[3].contains("!*"))
        let get = OwnerInbox.text(book.message("m_0000000001")!)
        #expect(get.hasPrefix("id: m_0000000001") && get.contains("state: needs action, open, unread") && get.contains("Run `./release.sh`"))
    }

    @Test func pruning() {
        var book = InboxBook()
        let now = Date()
        var old = message("m_0000000001")
        old.done = true
        old.doneAt = now.addingTimeInterval(-31 * 24 * 3600)
        book.add(old, now: now)
        #expect(book.messages.isEmpty)
        var recent = message("m_0000000002")
        recent.done = true
        recent.doneAt = now.addingTimeInterval(-29 * 24 * 3600)
        book.add(recent, now: now)
        #expect(book.messages.count == 1)
        // Over the cap: done ones first, then the oldest that need nothing; open ones stay.
        var big = InboxBook()
        let open = message("m_open000000", needsAction: true)
        big.add(open, now: now)
        for index in 0..<(OwnerInbox.maxMessages + 5) { big.add(message("m_\(String(format: "%010d", index))"), now: now) }
        #expect(big.messages.count == OwnerInbox.maxMessages)
        #expect(big.message(open.id) != nil)
        #expect(big.message("m_0000000000") == nil && big.message("m_\(String(format: "%010d", OwnerInbox.maxMessages + 4))") != nil)
    }

    @Test func timeline() {
        let now = Date()
        var first = message("m_0000000001", needsAction: true, at: now.addingTimeInterval(-100))
        first.replies = [InboxReply(id: "r_1", at: now.addingTimeInterval(-50), from: .owner, text: "ok"),
                         InboxReply(id: "r_2", at: now.addingTimeInterval(-40), from: .session, text: "done", answers: "r_1")]
        let second = message("m_0000000002", kind: .owner, project: "blog", at: now.addingTimeInterval(-60))
        let pending = OwnerDecision(id: "d_0000000001", question: "Q?", options: [], recommended: nil, context: nil,
                                    projectID: nil, project: "shop", sessionID: nil, session: "api", createdAt: now.addingTimeInterval(-70))
        var stale = OwnerDecision(id: "d_0000000002", question: "Old?", options: [], recommended: nil, context: nil,
                                  projectID: nil, project: "shop", sessionID: nil, session: "api", createdAt: now.addingTimeInterval(-30 * 24 * 3600))
        stale.status = .answered
        stale.answeredAt = now.addingTimeInterval(-29 * 24 * 3600)
        let entries = InboxTimeline.entries(messages: [first, second], decisions: [pending, stale], now: now)
        #expect(entries.map(\.id) == ["m_0000000001", "d_0000000001", "m_0000000002", "r_1", "r_2"])
        #expect(entries.map(\.isOwner) == [false, false, true, true, false])
        #expect(InboxTimeline.entries(messages: [first, second], decisions: [pending], project: "BLOG", now: now).map(\.id) == ["m_0000000002"])
        #expect(InboxTimeline.nextOpen(after: nil, in: entries)?.id == "m_0000000001")
        #expect(InboxTimeline.nextOpen(after: "m_0000000001", in: entries)?.id == "d_0000000001")
        #expect(InboxTimeline.nextOpen(after: "d_0000000001", in: entries)?.id == "m_0000000001")
        #expect(InboxTimeline.unreadCount(entries, seenUntil: now.addingTimeInterval(-65)) == 1)
    }

    @Test func routes() {
        #expect(SessionCLI.match(method: "POST", path: "/v1/cli/inbox") == .route(.inboxPost))
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/inbox") == .route(.inboxList))
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/inbox/m_0123456789") == .route(.inboxGet("m_0123456789")))
        #expect(SessionCLI.match(method: "POST", path: "/v1/cli/inbox/m_0123456789/done") == .route(.inboxDone("m_0123456789")))
        #expect(SessionCLI.match(method: "POST", path: "/v1/cli/inbox/mirror") == .route(.inboxMirror))
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/inbox/mirror") == .route(.inboxMirror))
        #expect(SessionCLI.match(method: "DELETE", path: "/v1/cli/inbox") == .methodNotAllowed)
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/inbox/m_1/done") == .methodNotAllowed)
        #expect(SessionCLI.match(method: "GET", path: "/v1/cli/inbox/m_1/x") == .notFound)
        // The same gate as decide: Claude sessions and the owner's terminals, not terminals a
        // session opened.
        for route: SessionCLI.Route in [.inboxPost, .inboxList, .inboxGet("m_1"), .inboxDone("m_1"), .inboxMirror] {
            #expect(route.scope == .decide)
            #expect(SessionCLI.scopes(openedBy: nil).contains(route.scope))
            #expect(!SessionCLI.scopes(openedBy: UUID()).contains(route.scope))
        }
        let filter = SessionCLI.inboxListFilter(["project": " shop ", "unread": "1", "needs_action": "0", "all": "1"])
        #expect(filter.project == "shop" && filter.unread && !filter.needsAction && filter.all)
        #expect(SessionCLI.inboxListFilter([:]).project == nil)
    }

    @Test func aSettledDecisionOrApprovalClosesThePostsAboutIt() {
        let agent = UUID(), other = UUID(), asked = Date(timeIntervalSince1970: 1_000_000)
        func post(_ id: String, session: UUID?, after: TimeInterval, ref: String? = nil, needs: Bool = true, done: Bool = false) -> InboxMessage {
            var message = InboxMessage(id: id, kind: .post, sessionID: session, session: "s", projectID: nil, project: "p",
                                       title: "t", body: "", needsAction: needs, ref: ref)
            message.createdAt = asked.addingTimeInterval(after)
            message.done = done
            return message
        }
        let messages = [
            post("m_0000000001", session: agent, after: 7),               // "approve it", no ref
            post("m_0000000002", session: other, after: 30, ref: "a_f2a820fba789"), // linked, another session
            post("m_0000000003", session: agent, after: 3_600),           // much later: something else
            post("m_0000000004", session: other, after: 7),               // another session, no ref
            post("m_0000000005", session: agent, after: 7, needs: false), // a plain report
            post("m_0000000006", session: agent, after: 7, done: true),   // already done
            post("m_0000000007", session: agent, after: 7, ref: "m_0000000009"), // about another message
        ]
        #expect(InboxMessage.settledBy("a_f2a820fba789", session: agent, createdAt: asked, in: messages) == ["m_0000000001", "m_0000000002"])
        #expect(InboxMessage.settledBy("d_1a2b3c4d5e", session: nil, createdAt: asked, in: messages).isEmpty)
        // An approval id is a valid --ref now.
        #expect((try? OwnerInbox.validate(title: "t", body: "", ref: "a_f2a820fba789").get())?.ref == "a_f2a820fba789")
    }
}
