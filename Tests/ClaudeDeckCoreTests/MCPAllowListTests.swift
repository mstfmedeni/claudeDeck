import Foundation
import Testing
@testable import ClaudeDeckCore

/// `preset set --mcp-only`: parsing the names, picking the servers, the launch arguments.
@Suite struct MCPAllowListTests {
    @Test func parsesNames() {
        #expect(MCPAllowList.parseNames("asc,revenuecat, pencil  claude-in-chrome") == ["asc", "revenuecat", "pencil", "claude-in-chrome"])
        #expect(MCPAllowList.parseNames("a,a,b") == ["a", "b"])
        #expect(MCPAllowList.parseNames("") == nil)
        #expect(MCPAllowList.parseNames(",") == nil)
        #expect(MCPAllowList.parseNames("bad name;rm") == nil)
        #expect(MCPAllowList.parseNames("--strict") != nil) // a name, never an option: it only selects
    }

    @Test func selectsByNameLaterScopesWin() {
        let user: [String: Any] = [
            "mcpServers": ["revenuecat": ["type": "http", "url": "https://user"], "astro": ["type": "http"],
                           "pencil": ["type": "stdio"], "pencil-desktop": ["type": "stdio"]],
            "projects": ["/p": ["mcpServers": ["revenuecat": ["type": "http", "url": "https://local"]]]],
        ]
        let projectFile: [String: Any] = ["mcpServers": ["graphify": ["type": "stdio"]]]
        let chosen = MCPAllowList.select(names: ["revenuecat", "graphify", "pencil", "nope"], userConfig: user, projectPath: "/p",
                                         projectFile: projectFile, pencilProvided: true)
        #expect(Set(chosen.servers.keys) == ["revenuecat", "graphify"])
        #expect((chosen.servers["revenuecat"] as? [String: Any])?["url"] as? String == "https://local")
        #expect(chosen.missing == ["nope"])
        // Without ClaudeDeck's Pencil config, the user's own pencil entry is used.
        let plain = MCPAllowList.select(names: ["pencil"], userConfig: user, projectPath: "/other", projectFile: nil, pencilProvided: false)
        #expect(Set(plain.servers.keys) == ["pencil"])
        #expect(MCPAllowList.wantsPencil(["asc", "pencil-desktop"]) && !MCPAllowList.wantsPencil(["asc"]))
    }

    @Test func configAndArgs() throws {
        let data = MCPAllowList.configData(["a": ["type": "http"]])
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect((object?["mcpServers"] as? [String: Any])?.keys.sorted() == ["a"])
        #expect(MCPAllowList.launchArgs(configPaths: ["/x", "/y"]) == ["--strict-mcp-config", "--mcp-config", "/x", "/y"])
        #expect(MCPAllowList.connectorsEnv["ENABLE_CLAUDEAI_MCP_SERVERS"] == "false")
    }

    @Test func presetKeepsAndClearsMcpOnly() throws {
        let preset = CLIPreset(projectID: UUID(), options: ClaudeLaunchOptions(model: "opus"), setBy: "x", mcpOnly: ["revenuecat"])
        #expect(preset.merged(options: ClaudeLaunchOptions(effort: "high"), compactAt: nil).mcpOnly == ["revenuecat"])
        #expect(preset.merged(options: ClaudeLaunchOptions(), compactAt: nil, mcpOnly: .some(nil)).mcpOnly == nil)
        #expect(preset.merged(options: ClaudeLaunchOptions(), compactAt: nil, mcpOnly: .some(["asc"])).mcpOnly == ["asc"])
        #expect(!CLIPreset(projectID: UUID(), options: ClaudeLaunchOptions(), setBy: "x", mcpOnly: []).isEmpty)
        let back = try JSONDecoder().decode(CLIPreset.self, from: JSONEncoder().encode(preset))
        #expect(back == preset)
        #expect(preset.summary.contains("mcp-only revenuecat"))
    }
}
