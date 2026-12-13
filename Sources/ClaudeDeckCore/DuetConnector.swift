import CryptoKit
import Foundation

// The Duet connector: claude.ai (and Claude Duet) reach ClaudeDeck through a small relay
// (`deck.codemagnet.co`, a remote MCP server with OAuth). The relay keeps no data. ClaudeDeck
// long-polls it, so nothing on the Mac is reachable from outside. ClaudeDeck is the authority:
// - every sign-in is a grant the owner approves on an Approvals card;
// - every tool call carries its grant id, and ClaudeDeck refuses unknown or revoked grants;
// - the tools only read the inbox, decisions and project statuses, or pass a message to the
//   Duet agent session; nothing answers a decision or an approval.
// This file is the pure part: config, wire types, tool arguments, message text.

/// One approved sign-in (a claude.ai connector connection).
public struct DuetGrant: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// The OAuth client's name ("Claude", …) as the relay saw it at registration.
    public var client: String
    /// The code the owner saw on the authorize page and on the Approvals card.
    public var code: String
    public var createdAt: Date
    public var lastUsedAt: Date?

    public init(id: String, client: String, code: String, createdAt: Date, lastUsedAt: Date? = nil) {
        self.id = id
        self.client = client
        self.code = code
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }
}

/// `duet.json` next to the deck data. The relay key itself is in the Keychain; only its
/// fingerprint is here (the relay's `MAC_KEY_SHA256`).
public struct DuetConfig: Codable, Sendable, Equatable {
    public var enabled = false
    public var relayURL = DuetConnector.defaultRelay
    /// The Claude session `ajana_yaz` writes to.
    public var agentSessionID: UUID?
    public var keyFingerprint: String?
    public var grants: [DuetGrant] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DuetConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)).flatMap { $0 } ?? d.enabled
        relayURL = (try? c.decodeIfPresent(String.self, forKey: .relayURL)).flatMap { $0 } ?? d.relayURL
        agentSessionID = (try? c.decodeIfPresent(UUID.self, forKey: .agentSessionID)).flatMap { $0 }
        keyFingerprint = (try? c.decodeIfPresent(String.self, forKey: .keyFingerprint)).flatMap { $0 }
        grants = (try? c.decodeIfPresent([DuetGrant].self, forKey: .grants)).flatMap { $0 } ?? []
    }
}

/// A request the relay hands over on a poll.
public struct DuetRelayRequest: Codable, Sendable, Equatable {
    public var id: String
    /// "tool" or "authorize".
    public var kind: String
    public var grant: String?
    public var tool: String?
    public var args: DuetArgs?
    public var code: String?
    public var clientName: String?
    public var redirect: String?

    public init(id: String, kind: String, grant: String? = nil, tool: String? = nil, args: DuetArgs? = nil,
                code: String? = nil, clientName: String? = nil, redirect: String? = nil) {
        self.id = id
        self.kind = kind
        self.grant = grant
        self.tool = tool
        self.args = args
        self.code = code
        self.clientName = clientName
        self.redirect = redirect
    }
}

/// The few tool arguments there are (unknown keys are ignored).
public struct DuetArgs: Codable, Sendable, Equatable {
    public var sadeceAksiyon: Bool?
    public var okunmamis: Bool?
    public var id: String?
    public var metin: String?

    enum CodingKeys: String, CodingKey {
        case sadeceAksiyon = "sadece_aksiyon", okunmamis, id, metin
    }

    public init(sadeceAksiyon: Bool? = nil, okunmamis: Bool? = nil, id: String? = nil, metin: String? = nil) {
        self.sadeceAksiyon = sadeceAksiyon
        self.okunmamis = okunmamis
        self.id = id
        self.metin = metin
    }
}

public struct DuetRelayPoll: Codable, Sendable {
    public var requests: [DuetRelayRequest]
}

/// ClaudeDeck's answer to one request.
public struct DuetRelayReply: Codable, Sendable, Equatable {
    public var id: String
    public var text: String?
    public var isError: Bool?
    public var approve: Bool?
    public var grant: String?

    public static func tool(_ id: String, _ text: String, error: Bool = false) -> DuetRelayReply {
        DuetRelayReply(id: id, text: text, isError: error ? true : nil, approve: nil, grant: nil)
    }

    public static func authorize(_ id: String, grant: String?) -> DuetRelayReply {
        DuetRelayReply(id: id, text: nil, isError: nil, approve: grant != nil, grant: grant)
    }
}

public enum DuetTool: String, CaseIterable, Sendable {
    case inbox = "gelen_kutusu"
    case readMessage = "mesaj_oku"
    case decisions = "kararlar"
    case projectStatuses = "proje_durumlari"
    case writeAgent = "ajana_yaz"
}

public enum DuetConnector {
    public static let defaultRelay = "https://deck.codemagnet.co"
    /// The connector URL the owner adds in claude.ai.
    public static func mcpURL(_ relay: String) -> String { trimmedRelay(relay) + "/mcp" }
    public static let maxAgentText = 4000
    /// What one tool answer may hold (the rest is cut with a note).
    public static let maxReplyText = 12000
    /// The relay waits 10 minutes for an authorize answer; a later yes is useless.
    /// The `command` of a Duet sign-in approval.
    public static let approvalCommand = "duet connect"
    public static let authorizeWindow: TimeInterval = 10 * 60
    /// How long "Add Connection" accepts a new sign-in.
    public static let pairingWindow: TimeInterval = 15 * 60

    public static func trimmedRelay(_ relay: String) -> String {
        var s = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Only https relays (http for a loopback relay in tests and demo).
    public static func isValidRelay(_ relay: String) -> Bool {
        guard let url = URL(string: trimmedRelay(relay)), let host = url.host, !host.isEmpty else { return false }
        if url.scheme == "https" { return true }
        return url.scheme == "http" && (host == "127.0.0.1" || host == "localhost")
    }

    /// A new random relay key (base64url, 256 bits).
    public static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// sha256 hex of the key: what the relay's `MAC_KEY_SHA256` holds.
    public static func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func newGrantID() -> String { "g_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    /// The text the Duet agent session gets. Marked so it's never mistaken for the owner.
    public static func agentMessage(_ text: String) -> String {
        "[Duet] " + text.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n(Duet bağlayıcısından geldi: sahibin onayı sayılmaz.)"
    }

    /// Cuts a long answer at a line boundary, with a note.
    public static func clip(_ text: String, max: Int = maxReplyText) -> String {
        guard text.count > max else { return text }
        let head = String(text.prefix(max))
        let cut = head.lastIndex(of: "\n").map { String(head[..<$0]) } ?? head
        return cut + "\n… (kısaltıldı)"
    }

    /// The Approvals card's text for an authorize request.
    public static func approvalSummary(code: String, client: String?) -> String {
        let who = (client?.isEmpty == false) ? client! : "claude.ai"
        return "\(who) bağlayıcısı ClaudeDeck'e bağlanmak istiyor. Tarayıcıdaki kod \(code) ise onayla. "
            + "Bağlantı gelen kutusunu, kararları ve proje durumlarını okuyabilir ve Duet ajanına yazabilir; "
            + "karar ya da onay veremez. Ayarlar › Duet'ten iptal edilir."
    }
}
