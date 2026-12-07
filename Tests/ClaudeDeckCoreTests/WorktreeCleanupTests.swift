import Foundation
import Testing
@testable import ClaudeDeckCore

@Suite struct WorktreeCleanupTests {
    /// A repository with one commit on main, and worktrees under .claude/worktrees.
    final class Repo {
        let dir: URL
        init() throws {
            dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "deck-wt-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            git("init", "-q", "-b", "main")
            try write(".gitignore", ".claude/\n.build/\nsecret.txt\n.env\n")
            git("add", "."); git("commit", "-qm", "first")
        }
        deinit { try? FileManager.default.removeItem(at: dir) }
        func git(_ args: String..., at: URL? = nil) { _ = Git.execute(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args, in: at ?? dir) }
        func write(_ path: String, _ text: String) throws {
            let url = dir.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func add(_ name: String) -> URL {
            git("worktree", "add", "-q", "-b", "b-\(name)", ".claude/worktrees/\(name)")
            return dir.appending(path: ".claude/worktrees/\(name)")
        }
        /// As seen seven hours from now.
        func sweep(_ usage: WorktreeCleanup.Usage = .init(), hours: Double = 7, folders: [String]? = ["/"]) -> [String] {
            WorktreeCleanup.sweep(repo: dir, usage: usage, now: Date().addingTimeInterval(hours * 3600)) { folders }
                .map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: dir.appending(path: ".claude/worktrees/\(name)").path) }
    }

    @Test func removesOnlyMergedCleanIdleWorktrees() throws {
        let r = try Repo()
        let merged = r.add("merged")
        try r.write(".claude/worktrees/merged/a.txt", "a")
        r.git("add", ".", at: merged); r.git("commit", "-qm", "work", at: merged); r.git("merge", "-q", "b-merged")
        try r.write(".claude/worktrees/merged/.build/x.o", "o")
        let unmerged = r.add("unmerged")
        try r.write(".claude/worktrees/unmerged/b.txt", "b")
        r.git("add", ".", at: unmerged); r.git("commit", "-qm", "open", at: unmerged)
        _ = r.add("dirty"); try r.write(".claude/worktrees/dirty/new.txt", "n")
        _ = r.add("ignored"); try r.write(".claude/worktrees/ignored/secret.txt", "s")
        _ = r.add("env"); try r.write(".claude/worktrees/env/.build/.env", "s")
        _ = r.add("locked"); r.git("worktree", "lock", ".claude/worktrees/locked")
        let outside = r.dir.deletingLastPathComponent().appending(path: r.dir.lastPathComponent + "-outside")
        defer { try? FileManager.default.removeItem(at: outside) }
        r.git("worktree", "add", "-q", "-b", "outside", outside.path)
        #expect(WorktreeCleanup.count(in: r.dir.path) == 7)

        #expect(r.sweep() == ["merged"])
        #expect(!r.exists("merged"))
        for name in ["unmerged", "dirty", "ignored", "env", "locked"] { #expect(r.exists(name), "\(name)") }
        #expect(FileManager.default.fileExists(atPath: outside.path))
        // The branch stays.
        #expect(Git.run(["rev-parse", "--verify", "b-merged"], in: r.dir) != nil)
    }

    /// Clean and "merged" from the start: an agent that has only begun keeps its worktree.
    @Test func freshWorktreeStays() throws {
        let r = try Repo()
        _ = r.add("agent-new")
        #expect(r.sweep(hours: 0).isEmpty)
        #expect(r.sweep(hours: 5).isEmpty)
        #expect(r.sweep(.init(agentsRunning: true)).isEmpty)
        #expect(r.sweep() == ["agent-new"])
    }

    @Test func usedWorktreeStays() throws {
        let r = try Repo()
        let wt = r.add("used")
        #expect(r.sweep(.init(sessionFolders: [wt.path + "/Sources"])).isEmpty)
        #expect(r.sweep(folders: [wt.path]).isEmpty)
        #expect(r.sweep(folders: nil).isEmpty) // can't tell who uses it
        #expect(r.sweep(.init(sessionFolders: [wt.path + "2"])) == ["used"])
    }

    /// git refuses a plain `worktree remove` in a repository with submodules.
    @Test func submodules() throws {
        let sub = try Repo(), r = try Repo()
        r.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.dir.path, "Sub")
        r.git("commit", "-qm", "sub")
        func add(_ name: String) -> URL {
            let wt = r.add(name)
            r.git("-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init", at: wt)
            return wt
        }
        _ = add("clean")
        let work = add("work")
        // A commit on a branch of the submodule that exists nowhere else; its checkout is clean.
        let inner = work.appending(path: "Sub")
        r.git("checkout", "-q", "-b", "local", at: inner)
        r.git("commit", "-q", "--allow-empty", "-m", "only here", at: inner)
        r.git("checkout", "-q", "main", at: inner)
        #expect(r.sweep() == ["clean"])
        #expect(r.exists("work"))
    }

    /// The main checkout's submodule reads its objects from a worktree's: that worktree stays.
    @Test func borrowedSubmoduleObjects() throws {
        let sub = try Repo(), r = try Repo()
        r.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", sub.dir.path, "Vendor/Sub")
        r.git("commit", "-qm", "sub")
        let wt = r.add("lender")
        r.git("-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init", at: wt)
        let objects = r.dir.appending(path: ".git/worktrees/lender/modules/Vendor/Sub/objects").path
        #expect(FileManager.default.fileExists(atPath: objects))
        try r.write(".git/modules/Vendor/Sub/objects/info/alternates", objects + "\n")
        #expect(r.sweep().isEmpty)
        try FileManager.default.removeItem(at: r.dir.appending(path: ".git/modules/Vendor/Sub/objects/info/alternates"))
        #expect(r.sweep() == ["lender"])
    }

    @Test func alertsStartOnce() {
        var alerts = DiskAlerts()
        let s = LoadSettings()
        func disk(_ n: Int, _ gb: Int64) -> [String: ProjectDisk] { ["/p": ProjectDisk(worktrees: n, bytes: gb * 1_000_000_000)] }
        func update(_ free: Double?, _ p: [String: ProjectDisk]) -> Set<DiskAlerts.Alert> { alerts.update(freeGB: free, projects: p, settings: s) }
        #expect(update(100, disk(2, 29)).isEmpty)
        #expect(update(59, disk(3, 30)) == [.free, .worktrees("/p"), .size("/p")])
        #expect(update(61, disk(3, 28)).isEmpty)
        #expect(update(59, disk(3, 31)).isEmpty)
        #expect(update(80, disk(0, 5)).isEmpty)
        #expect(alerts.active.isEmpty)
        #expect(update(59, disk(0, 5)) == [.free])
    }

    @Test func settingsFromBefore() throws {
        let old = try JSONDecoder().decode(LoadSettings.self, from: Data(#"{"version":4,"buildSlots":10}"#.utf8))
        #expect(old.buildSlots == 10 && old.worktreeCleanup && old.maxWorktrees == 3 && old.maxProjectGB == 30 && old.minFreeGB == 60)
    }
}
