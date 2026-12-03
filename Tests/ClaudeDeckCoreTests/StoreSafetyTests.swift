import Foundation
import Testing
@testable import ClaudeDeckCore

/// One unreadable entry must never empty a store (it once emptied the whole inbox).
struct StoreSafetyTests {
    @Test func inboxSkipsOnlyTheBadMessage() throws {
        let json = """
        {"messages":[{"id":"m_0000000001","title":"Bir"},{"title":"no id"},42,{"id":"m_0000000002","title":"İki",
          "replies":[{"from":"owner","text":"ok"},"bad"]}],"seenUntil":0}
        """
        let book = try JSONDecoder().decode(InboxBook.self, from: Data(json.utf8))
        #expect(book.messages.map(\.id) == ["m_0000000001", "m_0000000002"])
        #expect(book.messages[1].replies.count == 1)
        #expect(StoreSafety.count(of: "messages", in: Data(json.utf8)) == 4)
    }

    @Test func mergeAddsOnlyNewMessagesInDateOrder() {
        func message(_ id: String, _ at: Double) -> InboxMessage {
            InboxMessage(id: id, kind: .post, sessionID: nil, session: "s", projectID: nil, project: "p", title: id, body: "",
                         needsAction: false, createdAt: Date(timeIntervalSinceReferenceDate: at))
        }
        let a = message("m_000000000a", 20), b = message("m_000000000b", 10)
        var book = InboxBook()
        #expect(book.merge([a]) == 1)
        #expect(book.merge([a, b]) == 1)
        #expect(book.messages.map(\.id) == ["m_000000000b", "m_000000000a"])
        #expect(book.merge([b]) == 0)
    }

    @Test func decisionsSkipOnlyTheBadOne() throws {
        let good = OwnerDecision(id: "d_0000000001", question: "Evet mi?", options: ["Evet", "Hayır"], recommended: nil, context: nil,
                                 projectID: nil, project: "p", sessionID: nil, session: "s")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DecisionBook(decisions: [good]))) as! [String: Any]
        object["decisions"] = (object["decisions"] as! [Any]) + [["question": 3]]
        let data = try JSONSerialization.data(withJSONObject: object)
        let book = try JSONDecoder().decode(DecisionBook.self, from: data)
        #expect(book.decisions.map(\.id) == ["d_0000000001"])
        #expect(StoreSafety.count(of: "decisions", in: data) == 2)
    }

    @Test func keepCopyWritesASibling() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "inbox.json")
        try Data("{}".utf8).write(to: url)
        let copy = try #require(StoreSafety.keepCopy(of: url, reason: "unreadable"))
        #expect(copy.lastPathComponent.hasPrefix("inbox.unreadable-") && FileManager.default.fileExists(atPath: copy.path))
        StoreSafety.retire(url, as: "imported")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
