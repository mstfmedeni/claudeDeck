import Foundation

/// `preset set PROJECT --mcp-only a,b,c`: the project's Claude sessions load only these MCP
/// servers. ClaudeDeck writes a config with just them (taken from Claude Code's own config) and
/// starts `claude --strict-mcp-config --mcp-config <file>` with `ENABLE_CLAUDEAI_MCP_SERVERS=false`
/// (no claude.ai connectors), so each turn carries fewer tool definitions. Default off.
/// Contract: docs/agents.md.
public enum MCPAllowList {
    /// Turns claude.ai connectors off for the session (Claude Code's own switch).
    public static let connectorsEnv = ["ENABLE_CLAUDEAI_MCP_SERVERS": "false"]
    /// Names that mean Pencil: with Settings › Pencil on, ClaudeDeck's own Pen.app config
    /// (`PencilIntegration`) serves them, not the user's entries of the same names.
    public static let pencilNames: Set<String> = ["pencil", PencilIntegration.serverName]
    public static let maxNames = 40

    /// `a,b c` (commas, spaces or newlines): the names, each letters, digits, `.`, `_`, `-`
    /// (at most 64 characters, `maxNames` of them). nil: a bad name, or none.
    public static func parseNames(_ text: String) -> [String]? {
        let names = text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        guard !names.isEmpty, names.count <= maxNames else { return nil }
        var result: [String] = []
        for name in names {
            guard name.count <= 64, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return nil }
            if !result.contains(name) { result.append(name) }
        }
        return result
    }

    /// The servers named, from Claude Code's config (`~/.claude.json`: top-level `mcpServers`
    /// (user), the project's `.mcp.json` (project), then `projects[<path>].mcpServers` (local),
    /// later ones winning as in Claude Code). `missing`: names found nowhere. Pencil's names are
    /// left out when `pencilProvided` (ClaudeDeck passes its own config for it).
    public static func select(names: [String], userConfig: [String: Any], projectPath: String, projectFile: [String: Any]?,
                              pencilProvided: Bool) -> (servers: [String: Any], missing: [String]) {
        var available: [String: Any] = [:]
        let local = (userConfig["projects"] as? [String: Any])?[projectPath] as? [String: Any]
        for scope in [userConfig["mcpServers"], projectFile?["mcpServers"], local?["mcpServers"]] {
            for (name, server) in scope as? [String: Any] ?? [:] { available[name] = server }
        }
        var servers: [String: Any] = [:]
        var missing: [String] = []
        for name in names {
            if pencilProvided, pencilNames.contains(name) { continue }
            if let server = available[name] { servers[name] = server } else { missing.append(name) }
        }
        return (servers, missing)
    }

    /// Whether the list asks for Pencil.
    public static func wantsPencil(_ names: [String]) -> Bool { names.contains(where: pencilNames.contains) }

    /// `{"mcpServers": {…}}`.
    public static func configData(_ servers: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Arguments for `claude`, first on the command line: `--mcp-config` is variadic and the
    /// following `--flag` ends it.
    public static func launchArgs(configPaths: [String]) -> [String] {
        ["--strict-mcp-config", "--mcp-config"] + configPaths
    }
}
