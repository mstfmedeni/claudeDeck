import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct AntigravityUsageTests {
    @Test func parsesTheRealAnswer() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/agy-usage.json")
        let usage = try #require(AntigravityUsage.parse(try Data(contentsOf: url)))
        #expect(usage.groups.map(\.name) == ["Gemini Models", "Claude and GPT models"])
        let gemini = usage.groups[0]
        #expect(gemini.buckets.map(\.window) == ["weekly", "5h"])
        #expect(gemini.buckets[0].usedPercent == 0)
        #expect(gemini.buckets[1].resetsAt == ISO8601DateFormatter().date(from: "2026-12-15T03:20:07Z"))
        #expect(usage.groups[1].buckets[0].resetsAt == nil)
    }

    @Test func tightestAndPercent() {
        let group = AntigravityUsage.Group(name: "G", buckets: [
            .init(id: "w", window: "weekly", remaining: 0.7, resetsAt: nil),
            .init(id: "5", window: "5h", remaining: 0.25, resetsAt: nil),
            .init(id: "x", window: "5h", remaining: nil, resetsAt: nil),
        ])
        #expect(group.tightest?.id == "5")
        #expect(group.tightest?.usedPercent == 75)
    }

    @Test func signedOutOrGarbageIsNil() {
        #expect(AntigravityUsage.parse(Data("Error: Please sign in".utf8)) == nil)
        #expect(AntigravityUsage.parse(Data(#"{"status":"ERROR"}"#.utf8)) == nil)
    }
}
