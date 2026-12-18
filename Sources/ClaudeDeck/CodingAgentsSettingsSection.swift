import ClaudeDeckCore
import SwiftUI

/// Settings › Coding Agents: turn Antigravity and Codex on or off, and Codex's ChatGPT account.
/// docs/codex-plan.md.
struct CodingAgentsSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Antigravity") {
            Toggle("Use Antigravity (agy)", isOn: enabled(.antigravity))
            installState(.antigravity, install: "brew install --cask antigravity-cli")
            Text("Off: no new Antigravity sessions from the menus, the phone or `claudedeck new --agent antigravity` / `claudedeck agy run`, and its quota is no longer read. Open Antigravity terminals stay.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Codex (ChatGPT)") {
            Toggle("Use Codex", isOn: enabled(.codex))
            installState(.codex, install: "npm install -g @openai/codex")
            if model.agentAvailable(.codex) {
                LabeledContent("Account") {
                    HStack {
                        Text(model.codexAccountStatus ?? String(localized: "Checking…")).foregroundStyle(.secondary)
                        Button("Refresh") {
                            model.refreshCodexAccount()
                            model.codexUsage.refresh()
                        }
                    }
                }
                HStack {
                    Button("Sign In…") { model.signInToCodex() }
                    Button("Sign Out") { model.signOutOfCodex() }
                        .disabled(!signedIn)
                }
                Text("Sign In opens a terminal running `codex login`: finish it in the browser with your ChatGPT account, then press Refresh. The quota appears under the Claude meters in the sidebar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Codex sessions start from New Session menus and `claudedeck new --agent codex`; `claudedeck codex run --prompt -` runs one task headless.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            model.refreshAgentInstalls()
            if model.agentAvailable(.codex) { model.refreshCodexAccount() }
        }
    }

    private var signedIn: Bool {
        guard let status = model.codexAccountStatus?.lowercased() else { return false }
        return status.contains("logged in") && !status.contains("not logged in")
    }

    private func enabled(_ agent: TerminalAgent) -> Binding<Bool> {
        Binding(get: { model.deck.settings.allows(agent) }, set: { model.setAgentEnabled(agent, $0) })
    }

    @ViewBuilder
    private func installState(_ agent: TerminalAgent, install: String) -> some View {
        if model.deck.settings.allows(agent), !model.installedAgents.contains(agent) {
            LabeledContent("Not installed") {
                Text(install).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }
}
