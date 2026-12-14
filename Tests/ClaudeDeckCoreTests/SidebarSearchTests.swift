import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct SidebarSearchTests {
    @Test func everyWordMustMatchSomewhere() {
        #expect(SidebarSearch.matches(SidebarSearch.words("wake rel"), texts: ["Wakeroo · release", "Apps"]))
        #expect(SidebarSearch.matches(SidebarSearch.words("wakeroo apps"), texts: ["Wakeroo · release", "Apps"]))
        #expect(!SidebarSearch.matches(SidebarSearch.words("wakeroo design"), texts: ["Wakeroo · release", "Apps"]))
        #expect(!SidebarSearch.matches(SidebarSearch.words("   "), texts: ["anything"]))
    }

    @Test func caseAccentsAndTurkishI() {
        #expect(SidebarSearch.matches(SidebarSearch.words("GELİR"), texts: ["gelir raporu"]))
        #expect(SidebarSearch.matches(SidebarSearch.words("isik"), texts: ["Işık Lab"]))
        #expect(SidebarSearch.matches(SidebarSearch.words("ozet"), texts: ["Özet"]))
    }

    @Test func runningFirstThenRecent() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let now = Date()
        let candidates = [
            SidebarSearch.Candidate(id: a, texts: ["shop old"], isOpen: false, lastActivity: now.addingTimeInterval(-500)),
            SidebarSearch.Candidate(id: b, texts: ["shop new"], isOpen: false, lastActivity: now),
            SidebarSearch.Candidate(id: c, texts: ["shop live"], isOpen: true, lastActivity: nil),
            SidebarSearch.Candidate(id: d, texts: ["blog"], isOpen: true, lastActivity: now),
        ]
        #expect(SidebarSearch.results("shop", in: candidates) == [c, b, a])
    }
}
