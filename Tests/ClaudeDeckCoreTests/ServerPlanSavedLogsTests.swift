import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct ServerPlanSavedLogsTests {
    @Test func fileNamesStayPlain() {
        #expect(ServerPlanCLI.isValidSavedLogFile(""))
        #expect(ServerPlanCLI.isValidSavedLogFile("getsms-api-2026-12-31T21.log"))
        #expect(!ServerPlanCLI.isValidSavedLogFile("../etc/passwd"))
        #expect(!ServerPlanCLI.isValidSavedLogFile("a/b.log"))
        #expect(!ServerPlanCLI.isValidSavedLogFile(".."))
        #expect(!ServerPlanCLI.isValidSavedLogFile("a\nb"))
        #expect(!ServerPlanCLI.isValidSavedLogFile(String(repeating: "x", count: 201)))
    }

    @Test func answersOfEveryShapeBecomeLines() {
        func text(_ s: String) -> String { ServerPlanCLI.savedLogsOutcome(Data(s.utf8)).text }
        #expect(text("one\ntwo\n") == "one\ntwo")
        #expect(text(#"{"lines":["a","b"]}"#) == "a\nb")
        #expect(text(#"{"data":{"lines":[{"line":"a"}]}}"#) == "a")
        #expect(text(#"{"content":"x\ny\n"}"#) == "x\ny")
        #expect(text(#"{"files":[{"name":"f1.log","size":120},"f2.log"]}"#) == "f1.log  120\nf2.log")
        #expect(text(#"[]"#) == "no saved logs")
    }
}

@Suite struct ServerPlanDomainRenewTests {
    @Test func renewalTextShowsPriceAndNewExpiry() {
        let data = Data(#"{"domain":"example.com","charged_amount":12.98,"currency":"USD","order_id":"991","previous_expiry":"2027-02-01","new_expiry":"2028-02-01"}"#.utf8)
        let text = ServerPlanCLI.domainRenewText(data)
        #expect(text.contains("renewed: example.com for 1 year"))
        #expect(text.contains("charged: 12.98 USD"))
        #expect(text.contains("expires: 2028-02-01 (was 2027-02-01)"))
        #expect(text.contains("order: 991"))
    }

    @Test func quoteSaysNothingWasCharged() {
        let text = ServerPlanCLI.domainRenewQuoteText(domain: "example.com", summary: "12.98 USD, balance 40.00, expires 2027-02-01, approval d_1")
        #expect(text.contains("nothing was charged") && text.contains("--yes") && text.contains("12.98 USD"))
    }

    @Test func renewalIsOwnerGatedAndKnownAsMissingOn404() {
        let command = ServerPlanCLI.commands["domain-renew"]
        #expect(command?.gate == .owner && command?.scope == "domains_buy")
        #expect(ServerPlanCLI.missingWhen404.contains("domain-renew"))
        #expect(ServerPlanEvent.Kind(rawValue: "domain.renewed") == .domainRenewed)
    }
}
