import AppKit
import ClaudeDeckCore
import SwiftUI

/// Settings › Duet: the claude.ai / Claude Duet connector (AppModel+Duet.swift).
struct DuetSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let duet = model.duet
        Section {
            Toggle("Duet connector", isOn: Binding(get: { duet.config.enabled }, set: { duet.setEnabled($0) }))
            if duet.config.enabled {
                LabeledContent("Status") { statusText(duet.state).foregroundStyle(statusColor(duet.state)) }
            }
            LabeledContent("Connector URL") {
                HStack {
                    Text(verbatim: DuetConnector.mcpURL(duet.config.relayURL)).textSelection(.enabled)
                    Button("Copy") { copy(DuetConnector.mcpURL(duet.config.relayURL)) }
                }
            }
        } header: {
            Text("Claude Duet")
        } footer: {
            Text("Add the URL in claude.ai › Settings › Connectors › Add custom connector. Every sign-in needs Add Connection below and your approval on this Mac. The connector reads the inbox, pending decisions and project statuses and can write to the Duet agent; it can't answer decisions or approve anything. ClaudeDeck connects out to the relay: nothing on this Mac is reachable from outside.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section("Duet Agent") {
            Picker("Messages go to", selection: Binding(get: { duet.config.agentSessionID }, set: { duet.setAgentSession($0) })) {
                Text("None").tag(UUID?.none)
                ForEach(model.deck.sessions.filter { $0.kind == .claude }) { session in
                    Text(verbatim: sessionLabel(session)).tag(UUID?.some(session.id))
                }
            }
        }

        Section {
            if duet.config.grants.isEmpty {
                Text("No connections yet.").foregroundStyle(.secondary)
            }
            ForEach(duet.config.grants) { grant in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(grant.client) · \(grant.code)")
                        Text(grantDetail(grant)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Revoke", role: .destructive) { duet.revoke(grant.id) }
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let until = duet.pairingUntil, until > context.date {
                    HStack {
                        Label {
                            Text("Waiting for a sign-in · \(Duration.seconds(until.timeIntervalSince(context.date)).formatted(.time(pattern: .minuteSecond)))")
                        } icon: {
                            Image(systemName: "link.badge.plus")
                        }
                        .foregroundStyle(.mint)
                        Spacer()
                        Button("Stop") { duet.closePairing() }
                    }
                } else {
                    Button("Add Connection") { duet.openPairing() }
                        .disabled(!duet.config.enabled)
                }
            }
        } header: {
            Text("Connections")
        } footer: {
            Text("Press Add Connection before adding the connector in claude.ai: for 15 minutes one sign-in may ask, and you approve it here on the Mac. Outside that window sign-ins are refused without a card.")
        }

        Section("Relay") {
            LabeledContent("Address") { Text(verbatim: duet.config.relayURL).textSelection(.enabled) }
            if let fingerprint = duet.config.keyFingerprint {
                LabeledContent("Key fingerprint") {
                    HStack {
                        Text(verbatim: String(fingerprint.prefix(16)) + "…").font(.caption.monospaced())
                        Button("Copy") { copy(fingerprint) }
                    }
                }
            }
            Button("New Relay Key…") { duet.rotateKey() }
                .help("The relay must then get the new fingerprint (MAC_KEY_SHA256)")
        }
    }

    private func sessionLabel(_ session: DeckSession) -> String {
        let project = model.deck.project(session.projectID)?.name ?? ""
        return project.isEmpty ? session.name : "\(project) · \(session.name)"
    }

    private func grantDetail(_ grant: DuetGrant) -> String {
        let created = grant.createdAt.formatted(date: .abbreviated, time: .shortened)
        guard let used = grant.lastUsedAt else { return String(localized: "Connected \(created)") }
        return String(localized: "Connected \(created) · last used \(used.formatted(.relative(presentation: .named)))")
    }

    private func statusText(_ state: DuetController.LinkState) -> Text {
        switch state {
        case .off: Text("Off")
        case .connecting: Text("Connecting…")
        case .connected: Text("Connected to the relay")
        case .failing(let why): Text(verbatim: why)
        }
    }

    private func statusColor(_ state: DuetController.LinkState) -> Color {
        switch state {
        case .connected: .green
        case .failing: .red
        default: .secondary
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
