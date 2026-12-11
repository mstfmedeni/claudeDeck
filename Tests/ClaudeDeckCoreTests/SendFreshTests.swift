import Foundation
import Testing
@testable import ClaudeDeckCore

/// `claudedeck send ID --fresh`: the new session's first prompt.
@Suite struct SendFreshTests {
    @Test func reportLineComesFirst() {
        let caller = UUID()
        let prompt = SessionCLI.freshPrompt("Fix the login bug\nDetails…", callerName: "Lead", caller: caller)
        let lines = prompt.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 3)
        #expect(lines[0].contains("claudedeck send \(caller.uuidString) --enter"))
        #expect(lines[1] == "Fix the login bug")
    }

    @Test func scriptPassesFromToNew() {
        let script = SessionCLI.script
        #expect(script.contains("1:--fresh) fresh=1 ;;"))
        #expect(script.contains(#"call "/projects/self/sessions" --data-urlencode "from=$id""#))
    }
}
