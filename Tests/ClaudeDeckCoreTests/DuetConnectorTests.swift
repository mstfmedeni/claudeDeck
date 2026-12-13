import ClaudeDeckCore
import Foundation
import Testing

@Suite struct DuetConnectorTests {
    @Test func fingerprintIsSHA256Hex() {
        #expect(DuetConnector.fingerprint("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let key = DuetConnector.newKey()
        #expect(key.count == 43)
        #expect(!key.contains("+") && !key.contains("/") && !key.contains("="))
        #expect(DuetConnector.newKey() != key)
    }

    @Test func relayMustBeHTTPS() {
        #expect(DuetConnector.isValidRelay("https://deck.codemagnet.co/"))
        #expect(DuetConnector.isValidRelay("http://127.0.0.1:18105"))
        #expect(!DuetConnector.isValidRelay("http://deck.codemagnet.co"))
        #expect(!DuetConnector.isValidRelay("deck.codemagnet.co"))
        #expect(DuetConnector.mcpURL("https://deck.codemagnet.co//") == "https://deck.codemagnet.co/mcp")
    }

    @Test func decodesRelayRequests() throws {
        let json = #"{"requests":[{"id":"t_1","kind":"tool","grant":"g_x","tool":"gelen_kutusu","args":{"sadece_aksiyon":true,"extra":1}},"#
            + #"{"id":"a_1","kind":"authorize","code":"K7Q-4MX","clientName":"Claude","redirect":"https://claude.ai/api/mcp/auth_callback"}]}"#
        let poll = try JSONDecoder().decode(DuetRelayPoll.self, from: Data(json.utf8))
        #expect(poll.requests.count == 2)
        #expect(poll.requests[0].args?.sadeceAksiyon == true)
        #expect(DuetTool(rawValue: poll.requests[0].tool ?? "") == .inbox)
        #expect(poll.requests[1].code == "K7Q-4MX")
        let reply = try JSONEncoder().encode(DuetRelayReply.authorize("a_1", grant: nil))
        #expect(String(data: reply, encoding: .utf8)?.contains(#""approve":false"#) == true)
    }

    @Test func configDefaultsAndOldFiles() throws {
        let config = try JSONDecoder().decode(DuetConfig.self, from: Data(#"{"enabled":true}"#.utf8))
        #expect(config.enabled)
        #expect(config.relayURL == DuetConnector.defaultRelay)
        #expect(config.grants.isEmpty)
    }

    @Test func agentTextIsMarkedAndClipped() {
        let message = DuetConnector.agentMessage("  merhaba ")
        #expect(message.hasPrefix("[Duet] merhaba\n"))
        #expect(message.contains("onayı sayılmaz"))
        let long = (0..<2000).map { "satır \($0)" }.joined(separator: "\n")
        let clipped = DuetConnector.clip(long, max: 100)
        #expect(clipped.count < 130)
        #expect(clipped.hasSuffix("(kısaltıldı)"))
        #expect(DuetConnector.clip("kısa") == "kısa")
    }
}
