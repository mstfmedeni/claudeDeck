import ClaudeDeckCore
import Foundation

/// `preset set PROJECT --mcp-only …` at launch (`MCPAllowList`): a generated MCP config with only
/// the servers named, `--strict-mcp-config` and claude.ai connectors off. Projects without it
/// launch as before. Contract: docs/agents.md.
extension AppModel {
    struct MCPLaunch {
        /// First on the command line (`--mcp-config` is variadic; `--name` ends it).
        var args: [String]
        var environment: [String: String]
        /// Pencil's MCP is part of it.
        var pencil: Bool
    }

    /// `pencil`: what `PencilApp.launchArgs` gave (empty: setting off or Pen.app missing).
    func mcpLaunch(for session: DeckSession, pencil: [String], cwd: String, accountEnv: [String: String]) -> MCPLaunch {
        let plain = MCPLaunch(args: pencil, environment: [:], pencil: !pencil.isEmpty)
        guard session.kind == .claude, let names = cliPreset(for: session.projectID)?.mcpOnly else { return plain }
        // Pencil only when listed; its own config then serves the pencil names.
        let pencilArgs = MCPAllowList.wantsPencil(names) ? pencil : []
        let environment = ProcessInfo.processInfo.environment.merging(accountEnv) { $1 }
        var userConfig: [String: Any] = [:]
        if let file = ClaudeTrust.configFile(environment: environment, home: FileManager.default.homeDirectoryForCurrentUser.path, demo: Self.isDemo),
           let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            userConfig = object
        }
        let projectFile = (try? Data(contentsOf: URL(fileURLWithPath: cwd).appending(path: ".mcp.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let chosen = MCPAllowList.select(names: names, userConfig: userConfig, projectPath: cwd, projectFile: projectFile,
                                         pencilProvided: !pencilArgs.isEmpty)
        if !chosen.missing.isEmpty {
            logAgent("ClaudeDeck", inbound: false, "mcp-only · \(session.name): not found, skipped: \(chosen.missing.joined(separator: ", "))", ok: false)
        }
        // Server entries may hold secrets (env, headers): owner-only, one file per session.
        let directory = DeckDataStore.default().url.deletingLastPathComponent().appending(path: "mcp-only")
        let url = directory.appending(path: "\(session.id.uuidString).json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try MCPAllowList.configData(chosen.servers).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            logAgent("ClaudeDeck", inbound: false, "mcp-only · \(session.name): couldn't write its MCP config, starts with the usual servers", ok: false)
            return plain
        }
        let configs = Array(pencilArgs.dropFirst()) + [url.path]
        logAgent("ClaudeDeck", inbound: false, "mcp-only · \(session.name): MCP servers "
                 + ((chosen.servers.keys.sorted() + (pencilArgs.isEmpty ? [] : [PencilIntegration.serverName])).joined(separator: ", ")).nilIfEmpty("none"))
        return MCPLaunch(args: MCPAllowList.launchArgs(configPaths: configs), environment: MCPAllowList.connectorsEnv, pencil: !pencilArgs.isEmpty)
    }
}

private extension String {
    func nilIfEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
