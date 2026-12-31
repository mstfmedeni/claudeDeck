import Foundation

/// Codex 0.180 asks "Trust this folder?" even when the folder is trusted for the run with
/// `-c projects=…` (TerminalAgent.codexOptions): it reads only the trust saved in
/// ~/.codex/config.toml. A Codex terminal opened in a project folder is the owner trusting that
/// folder, so ClaudeDeck saves the same entry Codex saves when he answers yes, once, before the
/// start. Nothing else in the file changes; an entry already there (trusted or not) is kept.
public enum CodexTrust {
    /// The config file Codex reads (`CODEX_HOME`, else ~/.codex).
    public static func configURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["CODEX_HOME"], !home.isEmpty { return URL(filePath: home).appending(path: "config.toml") }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/config.toml")
    }

    /// The table header Codex writes for a folder: `[projects."<path>"]`.
    static func header(for folder: String) -> String? {
        TerminalAgent.tomlString(folder).map { "[projects.\($0)]" }
    }

    /// `config` with the folder's trusted entry appended, or nil when it already has an entry
    /// for the folder (or the path can't be written as TOML).
    public static func adding(_ folder: String, to config: String) -> String? {
        guard let header = header(for: folder) else { return nil }
        let present = config.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces) == header
        }
        guard !present else { return nil }
        var text = config
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        if !text.isEmpty { text += "\n" }
        return text + "\(header)\ntrust_level = \"trusted\"\n"
    }

    /// Saves the folder's trust in the config file when it has none. Returns whether it wrote.
    @discardableResult
    public static func trust(_ folder: String, configURL url: URL = configURL()) throws -> Bool {
        let fm = FileManager.default
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if fm.fileExists(atPath: url.path), existing.isEmpty,
           let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? Int, size > 0 {
            return false // Not UTF-8: leave it alone.
        }
        guard let updated = adding(folder, to: existing) else { return false }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mode = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0o600
        let temp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: Data(updated.utf8), attributes: [.posixPermissions: mode]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
        return true
    }
}
