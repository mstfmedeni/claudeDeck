import Foundation

/// Live auto-compact: while a Claude session runs, ClaudeDeck checks its real context size
/// (`Transcript.contextTokens`) each time a turn ends. Once it passes the session's threshold, the
/// session is asked to update its HANDOFF and gets `/compact` plus the continue message (the
/// `compact self` flow). Once per crossing: it fires again only after the context dropped below
/// the threshold. The app side lives in AppModel+LiveCompact.swift. Contract: docs/agents.md.
public enum LiveCompact {
    /// Settings default (`DeckSettings.liveCompactTokens`).
    public static let defaultTokens = 120_000
    /// The built-in threshold for the standing agents and service projects below.
    public static let agentTokens = 90_000
    /// Projects (by name, case ignored) that compact earlier by default: long-lived agents whose
    /// work survives in their docs, so a smaller context costs them nothing.
    public static let agentProjects: Set<String> = ["releasegate", "designgate", "ideascout", "aso", "serverplan", "claudedeck", "appfactory"]
    /// `--compact-at` bounds: below this a session would compact all the time.
    public static let minTokens = 20_000
    public static let maxTokens = 1_000_000

    /// The threshold for a project's sessions (0: off). The preset's `compactAt` wins (0 there
    /// is off too), then the built-in list, then the global setting.
    public static func threshold(projectName: String, presetCompactAt: Int?, global: Int) -> Int {
        if let presetCompactAt { return max(0, presetCompactAt) }
        if global <= 0 { return 0 }
        if agentProjects.contains(projectName.lowercased()) { return agentTokens }
        return global
    }

    /// What one check does. Below the threshold the session is armed again; over it, an armed
    /// session fires once and is disarmed. `armed` in the result is what to keep, but only when
    /// the compact actually starts (a check skipped for a guard leaves the state alone).
    public static func decide(tokens: Int, threshold: Int, armed: Bool) -> (fire: Bool, armed: Bool) {
        guard threshold > 0 else { return (false, true) }
        if tokens < threshold { return (false, true) }
        return armed ? (true, false) : (false, false)
    }

    /// `preset set --compact-at`: `90k`, `120K`, `120000`, `120_000`, or `off`/`0` (0). nil:
    /// not a number, or outside `minTokens...maxTokens`.
    public static func parseTokens(_ text: String) -> Int? {
        var value = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "")
        if value == "off" || value == "0" { return 0 }
        var factor = 1
        if value.hasSuffix("k") { factor = 1000; value.removeLast() }
        guard !value.isEmpty, value.count <= 7, value.allSatisfy(\.isASCII), let number = Int(value), number > 0 else { return nil }
        let tokens = number * factor
        return (minTokens...maxTokens).contains(tokens) ? tokens : nil
    }

    /// `125K` for the log and `preset show`.
    public static func label(_ tokens: Int) -> String {
        tokens <= 0 ? "off" : "\(tokens / 1000)K"
    }

    /// Whether the session's folder keeps a handoff (`docs/` or `HANDOFF.md`): only then is it
    /// asked to update it before the compact.
    public static func hasHandoff(in folder: String, fileManager: FileManager = .default) -> Bool {
        let root = URL(fileURLWithPath: folder)
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: root.appending(path: "docs").path, isDirectory: &isDir), isDir.boolValue { return true }
        return fileManager.fileExists(atPath: root.appending(path: "HANDOFF.md").path)
    }

    /// Typed before the compact, when the folder has a handoff.
    public static func handoffMessage(tokens: Int, threshold: Int) -> String {
        "[ClaudeDeck] Your context is at \(label(tokens)) (over \(label(threshold))): it will be compacted right after this turn. "
            + "Briefly update docs/HANDOFF.md now (what you are doing, the next step, gotchas). Do not start new work in this turn."
    }
}
