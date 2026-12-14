import Foundation
import Testing
@testable import ClaudeDeckCore

struct OwnerLinkTests {
    @Test func urlsRoundTrip() {
        for link in [OwnerLink.inbox("m_d635d7b6c5"), .decision("d_0123456789"), .wait("w_abcdef0123")] {
            #expect(OwnerLink(url: link.url) == link)
        }
        #expect(OwnerLink.inbox("m_d635d7b6c5").url.absoluteString == "claudedeck://inbox/m_d635d7b6c5")
        #expect(OwnerLink.decision("d_0123456789").url.absoluteString == "claudedeck://decision/d_0123456789")
        #expect(OwnerLink.wait("w_abcdef0123").url.absoluteString == "claudedeck://wait/w_abcdef0123")
    }

    @Test func idPrefixDecidesTheKind() {
        #expect(OwnerLink(url: URL(string: "claudedeck://inbox/d_0123456789")!) == .decision("d_0123456789"))
        #expect(OwnerLink(url: URL(string: "claudedeck://session/m_d635d7b6c5")!) == nil)
        #expect(OwnerLink(url: URL(string: "https://inbox/m_d635d7b6c5")!) == nil)
        #expect(OwnerLink(url: URL(string: "claudedeck://inbox/x_d635d7b6c5")!) == nil)
    }

    @Test func wordsFromTheTerminal() {
        #expect(OwnerLink(word: "(m_d635d7b6c5).") == .inbox("m_d635d7b6c5"))
        #expect(OwnerLink(word: "`d_0123456789`") == .decision("d_0123456789"))
        #expect(OwnerLink(word: "claudedeck://wait/w_abcdef0123,") == .wait("w_abcdef0123"))
        #expect(OwnerLink(word: "item_d635d7b6c5") == nil)
        #expect(OwnerLink(word: "promo.mp4") == nil)
    }

    @Test func linkifyMarksBareIdsAndKeepsLinks() {
        let text = try! AttributedString(markdown: "Detay **m_d635d7b6c5**, karar `d_0123456789`, [bak](https://x.co/w_abcdef0123).")
        let linked = OwnerLink.linkify(text)
        let links = linked.runs.compactMap { run in run.link.map { ($0.absoluteString, String(linked[run.range].characters)) } }
        #expect(links.contains { $0 == ("claudedeck://inbox/m_d635d7b6c5", "m_d635d7b6c5") })
        #expect(links.contains { $0 == ("claudedeck://decision/d_0123456789", "d_0123456789") })
        #expect(links.contains { $0.0 == "https://x.co/w_abcdef0123" })
        #expect(!links.contains { $0.0.hasPrefix("claudedeck://wait") })
    }

    @Test func searchFindsAnId() {
        let message = InboxMessage(id: "m_d635d7b6c5", kind: .post, sessionID: nil, session: "s", projectID: nil, project: "p", title: "Başlık", body: "gövde", needsAction: false)
        #expect(InboxQuery.matches(InboxQuery.searchText(.message(message)), words: InboxQuery.searchWords("m_d635d7b6c5")))
    }
}
