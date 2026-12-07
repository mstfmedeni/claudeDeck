import Foundation

// Finished git worktrees (Settings › Resources): ClaudeDeck removes the ones Claude Code made under
// `<repo>/.claude/worktrees` (`claude --worktree`, isolated sub-agents) once their work is in the
// main branch. Only the folder goes; the branch and its commits always stay.

public enum WorktreeKeep: String, Sendable, Equatable {
    case notOurs, locked, missing, session, agents, operation, gitError, changes, notMerged, ignoredFiles, submodule, borrowed, recent
}

public enum WorktreeCleanup {
    /// Nothing in the worktree changed for this long. A worktree that was just made is clean and
    /// merged too (its HEAD is the main branch's), so this is what keeps a starting agent's.
    public static let idle: TimeInterval = 6 * 3600
    /// Deleting many GB takes a while; killed halfway it would look changed forever.
    static let removeTimeout: TimeInterval = 3600

    /// What the app knows about who uses the worktrees.
    public struct Usage: Sendable {
        /// Folders of the deck's sessions, stopped ones included (they can't resume without it).
        public var sessionFolders: [String]
        /// A running session of the project has sub-agents or workflows at work.
        public var agentsRunning: Bool
        public init(sessionFolders: [String] = [], agentsRunning: Bool = false) {
            self.sessionFolders = sessionFolders
            self.agentsRunning = agentsRunning
        }
    }

    /// Repositories of a project: its folder and those up to two levels below that have linked worktrees.
    public static func repositories(in project: String) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        func visit(_ url: URL, _ depth: Int) {
            if fm.fileExists(atPath: url.appending(path: ".git/worktrees").path) { found.append(url) }
            guard depth < 2, let entries = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
            for entry in entries where !skippedFolders.contains(entry.lastPathComponent) {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true, values?.isSymbolicLink != true { visit(entry, depth + 1) }
            }
        }
        visit(URL(fileURLWithPath: project), 0)
        return found
    }

    private static let skippedFolders: Set<String> = ["node_modules", "Pods", "build", "DerivedData", "Vendor"]

    /// Linked worktrees of a project whose folders exist.
    public static func count(in project: String) -> Int {
        repositories(in: project).reduce(0) { $0 + Git.worktrees(in: $1).filter { !$0.isMain && !$0.isPrunable }.count }
    }

    /// Removes the finished worktrees of `repo`; the removed folders' paths. `workingFolders`: the
    /// working directories of all running processes (nil: unknown, nothing is removed), read only
    /// when there's something to remove.
    public static func sweep(repo: URL, usage: Usage, now: Date = Date(), idle: TimeInterval = idle,
                             workingFolders: () -> [String]?) -> [String] {
        let all = Git.worktrees(in: repo)
        guard let main = all.first, main.isMain, !main.isBare else { return [] }
        let candidates = all.dropFirst().filter { keep($0, main: main, usage: usage, now: now, idle: idle) == nil }
        guard !candidates.isEmpty else { return [] }
        var removed: [String] = []
        for worktree in candidates {
            guard let folders = workingFolders() else { break }
            guard !folders.contains(where: { isInside($0, worktree.path) }),
                  // Again: removing the ones before it may have taken minutes.
                  keep(worktree, main: main, usage: usage, now: max(now, Date()), idle: idle) == nil else { continue }
            // git refuses any worktree of a repository with submodules; `keep` looked into them.
            let force = hasSubmodules(worktree.path) ? ["--force"] : []
            if Git.execute(["worktree", "remove"] + force + [worktree.path], in: repo, timeout: removeTimeout).succeeded {
                removed.append(worktree.path)
            }
        }
        return removed
    }

    /// Why a worktree stays (nil: it is finished and can go).
    public static func keep(_ worktree: GitWorktree, main: GitWorktree, usage: Usage, now: Date = Date(),
                            idle: TimeInterval = idle) -> WorktreeKeep? {
        let path = worktree.path
        let dir = URL(fileURLWithPath: path)
        if worktree.isMain || worktree.isBare || !isInside(path, main.path + "/.claude/worktrees") { return .notOurs }
        if worktree.isLocked { return .locked }
        guard !worktree.isPrunable, FileManager.default.fileExists(atPath: path) else { return .missing }
        if usage.sessionFolders.contains(where: { isInside($0, path) }) { return .session }
        if usage.agentsRunning, dir.lastPathComponent.hasPrefix("agent-") { return .agents }

        guard let gitDir = Git.run(["rev-parse", "--absolute-git-dir"], in: dir)?.trimmingCharacters(in: .whitespacesAndNewlines), !gitDir.isEmpty else { return .gitError }
        // `.git` gone: git would answer for the main checkout instead.
        guard gitDir.contains("/worktrees/") else { return .gitError }
        for name in ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]
        where FileManager.default.fileExists(atPath: gitDir + "/" + name) { return .operation }

        guard let head = Git.run(["rev-parse", "HEAD"], in: dir)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return .gitError }
        let bases = ["refs/heads/main", "refs/heads/master"] + (main.branch.map { ["refs/heads/" + $0] } ?? [])
        guard bases.contains(where: { Git.run(["merge-base", "--is-ancestor", head, $0], in: dir) != nil }) else { return .notMerged }

        if changedRecently(dir, gitDir: gitDir, since: now.addingTimeInterval(-idle)) { return .recent }

        guard let status = Git.run(["status", "--porcelain", "-z", "--ignored", "--untracked-files=normal"], in: dir) else { return .gitError }
        if let reason = statusReason(status, in: dir) { return reason }
        if hasSubmodules(path) {
            // Their own changes, ignored files, stashes and commits no remote has would be lost.
            let check = "git status --porcelain --ignored && git stash list && git log HEAD --branches --not --remotes --format='?? %h' -n 1"
            guard let out = Git.run(["submodule", "--quiet", "foreach", "--quiet", "--recursive", check], in: dir) else { return .submodule }
            let lines = out.split(separator: "\n")
            if lines.contains(where: { !$0.hasPrefix("!! ") || !isBuildOutput(String($0.dropFirst(3))) }) { return .submodule }
            if objectsBorrowed(worktreeGitDir: gitDir, path: path, main: main) { return .borrowed }
        }
        return nil
    }

    /// `git status --porcelain -z --ignored`: any change keeps it, and so do ignored files that
    /// aren't build output (`git worktree remove` deletes those without asking).
    static func statusReason(_ status: String, in dir: URL) -> WorktreeKeep? {
        for entry in status.split(separator: "\0") {
            guard entry.hasPrefix("!! ") else { return .changes }
            let path = String(entry.dropFirst(3))
            if !isBuildOutput(path) { return .ignoredFiles }
            if holdsPrecious(dir.appending(path: path)) { return .ignoredFiles }
        }
        return nil
    }

    private static let buildFolders: Set<String> = [".build", "build", "DerivedData", "node_modules", "Pods", "graphify-out", ".DS_Store",
                                                    ".swiftpm", "xcuserdata", "__pycache__", ".graphify"]
    static func isBuildOutput(_ path: String) -> Bool {
        path.split(separator: "/").contains { part in
            buildFolders.contains(String(part)) || [".xcodeproj", ".log", ".pyc"].contains { part.hasSuffix($0) }
        }
    }

    /// Archives, installers, keys or env files inside an ignored folder. Packages' own folders
    /// (checkouts, node_modules) carry sample keys and aren't looked into.
    private static func holdsPrecious(_ url: URL) -> Bool {
        let bad: Set<String> = ["xcarchive", "ipa", "dmg", "p8", "p12", "pem", "key", "keystore", "jks", "mobileprovision"]
        func precious(_ u: URL) -> Bool {
            bad.contains(u.pathExtension.lowercased()) || u.lastPathComponent == ".env" || u.lastPathComponent.hasPrefix(".env.")
        }
        if precious(url) { return true }
        if url.lastPathComponent == "node_modules" { return false }
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return false }
        for case let entry as URL in walk {
            if ["checkouts", "SourcePackages", "node_modules", "ModuleCache", "ModuleCache.noindex", "index"].contains(entry.lastPathComponent) {
                walk.skipDescendants()
            } else if precious(entry) { return true }
        }
        return false
    }

    /// Anything three levels deep, or HEAD's log, changed after `since`.
    private static func changedRecently(_ dir: URL, gitDir: String, since: Date) -> Bool {
        let fm = FileManager.default
        func modified(_ path: String) -> Date? { (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
        if let date = modified(gitDir + "/logs/HEAD"), date > since { return true }
        func visit(_ path: String, _ depth: Int) -> Bool {
            if let date = modified(path), date > since { return true }
            guard depth < 3, let names = try? fm.contentsOfDirectory(atPath: path) else { return false }
            return names.contains { visit(path + "/" + $0, depth + 1) }
        }
        return visit(dir.path, 0)
    }

    /// Another checkout's submodule (the main one's included) reads its objects from this worktree's
    /// (`git submodule update --reference` writes `objects/info/alternates`): removing this one
    /// would leave that one without its commits. True too when it can't be told.
    private static func objectsBorrowed(worktreeGitDir: String, path: String, main: GitWorktree) -> Bool {
        let fm = FileManager.default
        guard let range = worktreeGitDir.range(of: "/worktrees/", options: .backwards) else { return true }
        let common = String(worktreeGitDir[..<range.lowerBound])
        /// Submodules' git folders nest by name ("Vendor/lib"), and inside each other's `modules`.
        func borrows(_ folder: String) -> Bool {
            if fm.fileExists(atPath: folder + "/objects") {
                let file = folder + "/objects/info/alternates"
                if fm.fileExists(atPath: file) {
                    guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return true }
                    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                        let target = line.hasPrefix("/") ? String(line) : folder + "/objects/" + line
                        if isInside(target, worktreeGitDir) || isInside(target, path) { return true }
                    }
                }
                return borrowsBelow(folder + "/modules")
            }
            return borrowsBelow(folder)
        }
        func borrowsBelow(_ folder: String) -> Bool {
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return fm.fileExists(atPath: folder) }
            return names.contains { name in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: folder + "/" + name, isDirectory: &isDir) && isDir.boolValue && borrows(folder + "/" + name)
            }
        }
        if borrows(common) { return true } // its own objects, then modules/
        guard let others = try? fm.contentsOfDirectory(atPath: common + "/worktrees") else { return true }
        return others.contains { name in
            let dir = common + "/worktrees/" + name
            return !Git.samePath(dir, worktreeGitDir) && borrowsBelow(dir + "/modules")
        }
    }

    private static func hasSubmodules(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path + "/.gitmodules") }

    /// `path` is `folder` or below it.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        func norm(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        let p = norm(path), f = norm(folder)
        return p == f || p.hasPrefix(f + "/")
    }
}

/// A project's worktrees and size on disk, as last measured.
public struct ProjectDisk: Codable, Sendable, Equatable {
    public var worktrees: Int
    public var bytes: Int64?
    public var measuredAt: Date?
    public init(worktrees: Int = 0, bytes: Int64? = nil, measuredAt: Date? = nil) {
        self.worktrees = worktrees
        self.bytes = bytes
        self.measuredAt = measuredAt
    }

    public static let gb: Double = 1_000_000_000
    public var sizeGB: Double? { bytes.map { Double($0) / Self.gb } }

    public func isOver(_ settings: LoadSettings) -> Bool {
        worktrees >= settings.maxWorktrees || (sizeGB ?? 0) >= Double(settings.maxProjectGB)
    }
}

/// Which disk warnings are on. Each is told once when it starts and again only after it cleared
/// by a margin, so a value around its limit doesn't repeat it.
public struct DiskAlerts: Codable, Sendable, Equatable {
    public enum Alert: Codable, Sendable, Hashable {
        case free
        /// By path: two deck entries of the same folder warn once.
        case worktrees(String)
        case size(String)
    }

    public private(set) var active: Set<Alert> = []
    public init() {}

    /// The alerts that just started.
    public mutating func update(freeGB: Double?, projects: [String: ProjectDisk], settings: LoadSettings) -> Set<Alert> {
        var next: Set<Alert> = []
        func check(_ alert: Alert, on: Bool, stays: Bool) { if on || (stays && active.contains(alert)) { next.insert(alert) } }
        if let freeGB {
            check(.free, on: freeGB < Double(settings.minFreeGB), stays: freeGB < Double(settings.minFreeGB) * 1.15)
        } else if active.contains(.free) { next.insert(.free) }
        for (path, disk) in projects {
            check(.worktrees(path), on: disk.worktrees >= settings.maxWorktrees, stays: false)
            let size = disk.sizeGB ?? 0
            check(.size(path), on: size >= Double(settings.maxProjectGB), stays: size >= Double(settings.maxProjectGB) * 0.9)
        }
        let started = next.subtracting(active)
        active = next
        return started
    }
}
