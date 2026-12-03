import Foundation
import Testing
@testable import ClaudeDeckCore

struct AddDirTests {
    @Test func parsesValidatesAndPassesAddDir() throws {
        let options = try SessionCLI.launchOptions(["add_dir": "/tmp\n~/Desktop\n/tmp", "allow": "Edit"]).get()
        #expect(options.addDirs == ["/tmp", "~/Desktop"])
        let args = options.arguments(cliCommand: nil)
        // One flag per existing folder, `~` expanded, before the variadic --allowedTools.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(args.starts(with: ["--add-dir", "/tmp", "--add-dir", home + "/Desktop"]) || args.starts(with: ["--add-dir", "/tmp"]))
        #expect(args.firstIndex(of: "--allowedTools")! > args.lastIndex(of: "--add-dir")!)
        #expect(options.summary.contains("add-dir /tmp"))
        if case .failure(let refusal) = SessionCLI.launchOptions(["add_dir": "relative/dir"]) { #expect(refusal == .badAddDir) }
        else { Issue.record("relative dir accepted") }
    }

    @Test func presetFillsAddDirAndRoundTrips() throws {
        let preset = ClaudeLaunchOptions(addDirs: ["/a"])
        #expect(ClaudeLaunchOptions(model: "opus").over(preset).addDirs == ["/a"])
        #expect(ClaudeLaunchOptions(addDirs: ["/b"]).over(preset).addDirs == ["/b"])
        let back = try JSONDecoder().decode(ClaudeLaunchOptions.self, from: JSONEncoder().encode(preset))
        #expect(back.addDirs == ["/a"] && !back.isEmpty)
        let old = try JSONDecoder().decode(ClaudeLaunchOptions.self, from: Data(#"{"model":"opus"}"#.utf8))
        #expect(old.addDirs.isEmpty)
    }
}
