import ClaudeDeckCore
import Foundation
import Security

/// The Duet connector's Mac side (DuetConnector.swift): config in duet.json, the relay key in
/// the Keychain, a long-poll loop to the relay while it's on, sign-ins approved on an Approvals
/// card, and the tools run against the inbox, decisions, project statuses and the Duet agent.
@MainActor
@Observable
final class DuetController {
    enum LinkState: Equatable {
        case off
        case connecting
        case connected
        case failing(String)
    }

    private(set) var config = DuetConfig()
    private(set) var state: LinkState = .off
    private(set) var lastPoll: Date?
    /// Sign-in requests are only shown while this is in the future ("Add Connection" in
    /// Settings › Duet); outside it they're refused at once, with no card.
    private(set) var pairingUntil: Date?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored weak var model: AppModel?

    private var configURL: URL { DeckDataStore.default().url.deletingLastPathComponent().appending(path: "duet.json") }
    /// One key per data folder, so a demo copy never shares the real one.
    private var keychainAccount: String { "relay-key-" + DuetConnector.fingerprint(configURL.path).prefix(16) }
    private static let keychainService = "co.codemagnet.ClaudeDeck.duet"

    func load() {
        if let data = try? Data(contentsOf: configURL), let decoded = try? JSONDecoder.iso.decode(DuetConfig.self, from: data) {
            config = decoded
        }
        if config.enabled, key() == nil { _ = rotateKey() }
        if config.enabled { start() }
        // Demo copies only (E2E): start with the Add Connection window open.
        if AppModel.isDemo, ProcessInfo.processInfo.environment["CLAUDEDECK_DEMO_DUET_PAIRING"] == "1" { openPairing() }
    }

    private func save() {
        guard let data = try? JSONEncoder.isoPretty.encode(config) else { return }
        try? data.write(to: configURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        config.enabled = on
        if on, key() == nil { _ = rotateKey() }
        save()
        on ? start() : stop()
        model?.logAgent("Duet", inbound: false, on ? "connector on" : "connector off")
    }

    func setRelay(_ relay: String) {
        guard DuetConnector.isValidRelay(relay) else { return }
        config.relayURL = DuetConnector.trimmedRelay(relay)
        save()
        if config.enabled { stop(); start() }
    }

    func setAgentSession(_ id: UUID?) {
        config.agentSessionID = id
        save()
    }

    var isPairing: Bool { (pairingUntil ?? .distantPast) > Date() }

    /// Opens the window in which a new claude.ai sign-in may raise an approval card.
    func openPairing() {
        pairingUntil = Date().addingTimeInterval(DuetConnector.pairingWindow)
        model?.logAgent("Duet", inbound: false, "add-connection window open for \(Int(DuetConnector.pairingWindow / 60)) minutes")
    }

    func closePairing() {
        pairingUntil = nil
    }

    func revoke(_ grantID: String) {
        config.grants.removeAll { $0.id == grantID }
        save()
        model?.logAgent("Duet", inbound: false, "connection \(grantID.prefix(10)) revoked")
    }

    /// A new relay key: the relay's MAC_KEY_SHA256 must be updated to the new fingerprint.
    @discardableResult
    func rotateKey() -> String? {
        let key = DuetConnector.newKey()
        guard writeKey(key) else { return nil }
        config.keyFingerprint = DuetConnector.fingerprint(key)
        save()
        if config.enabled { stop(); start() }
        return config.keyFingerprint
    }

    // MARK: Keychain

    private func key() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService,
                                    kSecAttrAccount as String: keychainAccount, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func writeKey(_ key: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.keychainService,
                                   kSecAttrAccount as String: keychainAccount]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    // MARK: The poll loop

    func start() {
        guard loop == nil, config.enabled else { return }
        state = .connecting
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        state = .off
    }

    private func run() async {
        var backoff: Double = 2
        while !Task.isCancelled, config.enabled {
            guard let key = key(), DuetConnector.isValidRelay(config.relayURL),
                  let url = URL(string: DuetConnector.trimmedRelay(config.relayURL) + "/mac/poll") else {
                state = .failing(String(localized: "No relay key or relay address"))
                try? await Task.sleep(for: .seconds(30))
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 40)
            request.httpMethod = "POST"
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    state = .failing(status == 401 ? String(localized: "The relay refused the key (fingerprint not set on the relay?)")
                                                   : String(localized: "Relay answered \(status)"))
                    try? await Task.sleep(for: .seconds(backoff))
                    backoff = min(backoff * 2, 60)
                    continue
                }
                backoff = 2
                state = .connected
                lastPoll = Date()
                let poll = try JSONDecoder().decode(DuetRelayPoll.self, from: data)
                for item in poll.requests {
                    Task { [weak self] in await self?.handle(item, key: key) }
                }
            } catch {
                if Task.isCancelled { break }
                state = .failing(error.localizedDescription)
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2, 60)
            }
        }
    }

    private func reply(_ reply: DuetRelayReply, key: String) async -> Bool {
        guard let url = URL(string: DuetConnector.trimmedRelay(config.relayURL) + "/mac/reply") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(reply)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONDecoder().decode([String: Bool].self, from: data) else { return false }
        return answer["delivered"] == true
    }

    private func handle(_ item: DuetRelayRequest, key: String) async {
        switch item.kind {
        case "authorize": await authorize(item, key: key)
        case "tool":
            let (text, error) = runTool(item)
            _ = await reply(.tool(item.id, DuetConnector.clip(text), error: error), key: key)
        default:
            _ = await reply(.tool(item.id, "Bilinmeyen istek", error: true), key: key)
        }
    }

    // MARK: Sign-in

    private func authorize(_ item: DuetRelayRequest, key: String) async {
        guard let model, let code = item.code else { return }
        let client = item.clientName?.isEmpty == false ? item.clientName! : "claude.ai"
        guard isPairing else {
            model.logAgent("Duet", inbound: true, "sign-in request \(code) from \(client) refused: no add-connection window open", ok: false)
            _ = await reply(.authorize(item.id, grant: nil), key: key)
            return
        }
        var approval = model.makeApproval(UUID(), kind: .other, command: DuetConnector.approvalCommand, target: code,
                                          summary: DuetConnector.approvalSummary(code: code, client: client),
                                          title: String(localized: "Duet wants to connect to ClaudeDeck · \(code)"))
        // A new connection is approved on the Mac only, never from the paired phone.
        approval.phoneMayApprove = false
        model.logAgent("Duet", inbound: true, "sign-in request \(code) from \(client): waiting for the owner")
        // The relay gives up after 10 minutes: withdraw the card then.
        let expiry = Task { [weak model] in
            try? await Task.sleep(for: .seconds(DuetConnector.authorizeWindow))
            _ = model?.approvals.cancel(approval.id, from: "duet")
        }
        // Demo copies only (tools/demo.sh E2E): the card is answered as if the owner clicked it.
        if AppModel.isDemo, ProcessInfo.processInfo.environment["CLAUDEDECK_DEMO_DUET_APPROVE"] == "1" {
            Task { [weak model] in
                try? await Task.sleep(for: .seconds(1))
                model?.answerApproval(approval.id, approve: true, from: "mac")
            }
        }
        let approved = await model.awaitApproval(approval)
        expiry.cancel()
        // Nothing replays a Duet card: settle it like a finished gated call.
        model.approvalCallFinished(approval.id, AgentHTTPResponse(status: approved ? 200 : 403, body: Data()), line: nil)
        guard approved else {
            _ = await reply(.authorize(item.id, grant: nil), key: key)
            return
        }
        let grant = DuetGrant(id: DuetConnector.newGrantID(), client: client, code: code, createdAt: Date())
        config.grants.append(grant)
        save()
        // One window, one connection: other cards from this window are withdrawn.
        closePairing()
        for other in model.approvals.pending where other.command == DuetConnector.approvalCommand && other.id != approval.id {
            _ = model.approvals.cancel(other.id, from: "duet")
        }
        if await reply(.authorize(item.id, grant: grant.id), key: key) {
            model.logAgent("Duet", inbound: false, "sign-in \(code) approved: connection \(grant.id.prefix(10))")
        } else {
            // Nobody waits for it any more: no grant without a sign-in behind it.
            revoke(grant.id)
        }
    }

    // MARK: Tools

    private func runTool(_ item: DuetRelayRequest) -> (String, Bool) {
        guard let model else { return ("ClaudeDeck hazır değil.", true) }
        guard let grantID = item.grant, let index = config.grants.firstIndex(where: { $0.id == grantID }) else {
            model.logAgent("Duet", inbound: true, "tool \(item.tool ?? "?") refused: unknown or revoked connection", ok: false)
            return ("Bu bağlantı ClaudeDeck'te iptal edilmiş. Bağlayıcıyı claude.ai'de yeniden bağla.", true)
        }
        config.grants[index].lastUsedAt = Date()
        save()
        guard let tool = item.tool.flatMap(DuetTool.init(rawValue:)) else { return ("Bilinmeyen araç.", true) }
        let args = item.args ?? DuetArgs()
        model.logAgent("Duet", inbound: true, "tool \(tool.rawValue)")
        let caller = UUID()
        switch tool {
        case .inbox:
            var form: [String: String] = [:]
            if args.sadeceAksiyon == true { form["needs_action"] = "1" }
            if args.okunmamis == true { form["unread"] = "1" }
            return text(model.cliInboxList(form: form, json: false))
        case .readMessage:
            guard let id = args.id?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return ("id gerekli.", true) }
            return text(model.cliInboxGet(id, json: false))
        case .decisions:
            return text(model.cliDecisions(form: ["pending": "1"], json: false))
        case .projectStatuses:
            return text(model.cliProjectStatus(caller, route: .projectStatuses, form: [:], json: false))
        case .writeAgent:
            return writeAgent(args.metin ?? "", model: model)
        }
    }

    private func text(_ response: AgentHTTPResponse) -> (String, Bool) {
        let body = (String(data: response.body, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // A list with only its header line is an empty list.
        let empty = body.isEmpty || (response.status < 400 && !body.contains("\n") && body.hasPrefix("ID "))
        return (empty ? "Kayıt yok." : body, response.status >= 400)
    }

    private func writeAgent(_ raw: String, model: AppModel) -> (String, Bool) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ("metin boş.", true) }
        guard text.count <= DuetConnector.maxAgentText else { return ("metin çok uzun (en fazla \(DuetConnector.maxAgentText) karakter).", true) }
        guard let id = config.agentSessionID, let session = model.deck.session(id), session.kind == .claude else {
            return ("Duet ajanı seçilmemiş (ClaudeDeck › Ayarlar › Duet).", true)
        }
        let message = DuetConnector.agentMessage(text)
        model.logAgent("Duet", inbound: true, "ajana_yaz → \(session.name) · " + String(text.prefix(80)))
        if model.terminals.isRunning(id) {
            model.enqueue(id, text: message)
            return ("İletildi: \(session.name)", false)
        }
        switch model.autoResume(id, text: message, caller: nil, callerName: "Duet", what: "Duet message", byOwner: false) {
        case .resumed, .queued:
            return ("İletildi: \(session.name) (oturum yeniden başlatılıyor)", false)
        case .notResumed(let why):
            model.enqueue(id, text: message)
            model.logAgent("Duet", inbound: true, "message for \(session.name) queued (not resumed: \(why))", ok: false)
            return ("Sıraya alındı: \(session.name) şu an kapalı ve kendiliğinden başlatılamadı; açıldığında okuyacak.", false)
        }
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

private extension JSONEncoder {
    static var isoPretty: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}
