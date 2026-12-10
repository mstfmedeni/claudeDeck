import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct ActivityLogFileTests {
    @Test func aLineIsOneLineWithDirectionAndFailure() {
        let date = Date(timeIntervalSince1970: 1_796_926_701)
        let ok = ActivityLogFile.line(date: date, inbound: true, agent: "AppFactory", summary: "claudedeck send\n→ X", ok: true)
        #expect(ok == "2026-12-10T18:18:21Z ← AppFactory: claudedeck send → X\n")
        let failed = ActivityLogFile.line(date: date, inbound: false, agent: "ClaudeDeck", summary: "couldn't move", ok: false)
        #expect(failed == "2026-12-10T18:18:21Z → ! ClaudeDeck: couldn't move\n")
    }

    @Test func entriesAppendAndRotatePastTheLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "activity-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ActivityLogFile(directory: dir, maxBytes: 200)
        for index in 0..<3 { log.append(inbound: false, agent: "ClaudeDeck", summary: "entry \(index)", ok: true) }
        log.flush()
        let first = try String(contentsOf: log.url, encoding: .utf8)
        #expect(first.split(separator: "\n").count == 3)
        // Past 200 bytes: the next write starts a new file and keeps the old one as .1.
        for index in 3..<8 { log.append(inbound: false, agent: "ClaudeDeck", summary: "entry \(index)", ok: true) }
        log.flush()
        let rotated = log.url.appendingPathExtension("1")
        #expect(FileManager.default.fileExists(atPath: rotated.path))
        let current = try String(contentsOf: log.url, encoding: .utf8)
        #expect(current.contains("entry 7"))
        #expect(!current.contains("entry 0"))
    }
}
