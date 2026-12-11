import Foundation
import Testing
@testable import ClaudeDeckCore

/// Live auto-compact: thresholds, the once-per-crossing decision, `--compact-at` and the preset.
@Suite struct LiveCompactTests {
    @Test func thresholdOrder() {
        #expect(LiveCompact.threshold(projectName: "Wakeroo", presetCompactAt: nil, global: 120_000) == 120_000)
        #expect(LiveCompact.threshold(projectName: "releaseGATE", presetCompactAt: nil, global: 120_000) == 90_000)
        #expect(LiveCompact.threshold(projectName: "claudeDeck", presetCompactAt: nil, global: 150_000) == 90_000)
        #expect(LiveCompact.threshold(projectName: "ASO", presetCompactAt: 60_000, global: 120_000) == 60_000)
        #expect(LiveCompact.threshold(projectName: "ASO", presetCompactAt: 0, global: 120_000) == 0)
        #expect(LiveCompact.threshold(projectName: "ASO", presetCompactAt: nil, global: 0) == 0)
        #expect(LiveCompact.threshold(projectName: "App", presetCompactAt: 100_000, global: 0) == 100_000)
    }

    @Test func oncePerCrossing() {
        #expect(LiveCompact.decide(tokens: 100_000, threshold: 120_000, armed: true) == (false, true))
        #expect(LiveCompact.decide(tokens: 125_000, threshold: 120_000, armed: true) == (true, false))
        #expect(LiveCompact.decide(tokens: 130_000, threshold: 120_000, armed: false) == (false, false))
        #expect(LiveCompact.decide(tokens: 30_000, threshold: 120_000, armed: false) == (false, true))
        #expect(LiveCompact.decide(tokens: 500_000, threshold: 0, armed: true) == (false, true))
    }

    @Test func parsesCompactAt() {
        #expect(LiveCompact.parseTokens("90k") == 90_000)
        #expect(LiveCompact.parseTokens("120K") == 120_000)
        #expect(LiveCompact.parseTokens("120000") == 120_000)
        #expect(LiveCompact.parseTokens("120_000") == 120_000)
        #expect(LiveCompact.parseTokens("off") == 0)
        #expect(LiveCompact.parseTokens("0") == 0)
        #expect(LiveCompact.parseTokens("5k") == nil)
        #expect(LiveCompact.parseTokens("2000k") == nil)
        #expect(LiveCompact.parseTokens("lots") == nil)
        #expect(LiveCompact.parseTokens("-90k") == nil)
        #expect(LiveCompact.label(125_400) == "125K")
        #expect(LiveCompact.label(0) == "off")
    }

    @Test func handoffFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "livecompact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!LiveCompact.hasHandoff(in: dir.path))
        try Data().write(to: dir.appending(path: "HANDOFF.md"))
        #expect(LiveCompact.hasHandoff(in: dir.path))
        try FileManager.default.removeItem(at: dir.appending(path: "HANDOFF.md"))
        try FileManager.default.createDirectory(at: dir.appending(path: "docs"), withIntermediateDirectories: true)
        #expect(LiveCompact.hasHandoff(in: dir.path))
    }

    @Test func presetKeepsWhatIsNotGiven() throws {
        let project = UUID()
        let preset = CLIPreset(projectID: project, options: ClaudeLaunchOptions(model: "opus"), setBy: "lead", compactAt: 90_000)
        // Only --compact-at: the launch options stay.
        let a = preset.merged(options: ClaudeLaunchOptions(), compactAt: 0)
        #expect(a.options.model == "opus" && a.compactAt == 0 && !a.isEmpty)
        // Only launch options: compactAt stays.
        let b = preset.merged(options: ClaudeLaunchOptions(effort: "high"), compactAt: nil)
        #expect(b.options == ClaudeLaunchOptions(effort: "high") && b.compactAt == 90_000)
        // A preset with only compactAt isn't empty.
        #expect(!CLIPreset(projectID: project, options: ClaudeLaunchOptions(), setBy: "x", compactAt: 0).isEmpty)
        #expect(CLIPreset(projectID: project, options: ClaudeLaunchOptions(), setBy: "x").isEmpty)
        // Old deck.json without the field decodes; the new one round-trips.
        let old = try JSONEncoder().encode(CLIPreset(projectID: project, options: ClaudeLaunchOptions(), setBy: "x"))
        #expect(try JSONDecoder().decode(CLIPreset.self, from: old).compactAt == nil)
        let back = try JSONDecoder().decode(CLIPreset.self, from: JSONEncoder().encode(preset))
        #expect(back == preset)
        let info = try String(decoding: JSONEncoder().encode(SessionCLIPresetInfo(projectId: project, project: "P", preset: preset)), as: UTF8.self)
        #expect(info.contains("\"compactAt\":90000"))
    }

    @Test func settingDefaultsForOldFiles() throws {
        let settings = try JSONDecoder().decode(DeckSettings.self, from: Data("{}".utf8))
        #expect(settings.liveCompactTokens == 120_000)
    }
}
