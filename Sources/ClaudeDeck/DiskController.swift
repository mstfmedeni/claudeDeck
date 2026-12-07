import ClaudeDeckCore
import Foundation
import Observation
import SwiftUI

/// Disk use (Settings › Resources): each project's worktrees and size for the sidebar and the
/// Portfolio, finished worktrees removed (WorktreeCleanup.swift), and one notification when a
/// limit is crossed. All off the main thread; sizes (`du`) are read rarely, in the background.
@MainActor
@Observable
final class DiskController {
    static let shared = DiskController()

    /// By project folder.
    private(set) var projects: [String: ProjectDisk] = [:]
    private(set) var freeGB: Double?
    @ObservationIgnored private var alerts = DiskAlerts()
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// AttentionCenter shows it (title, body).
    @ObservationIgnored var onNotice: ((String, String) -> Void)?

    static let interval: Duration = .seconds(10 * 60)
    /// Worktrees are looked at every third tick; a project's size is read again after this long.
    static let sweepTicks = 3
    static let sizeAge: TimeInterval = 12 * 3600

    private struct Saved: Codable {
        var projects: [String: ProjectDisk]
        var alerts: DiskAlerts
    }

    private init() {}

    func disk(of project: Project) -> ProjectDisk? { projects[project.path] }

    func start(model: AppModel) {
        guard task == nil else { return }
        self.model = model
        if let data = try? Data(contentsOf: url(model)), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            projects = saved.projects
            alerts = saved.alerts
        }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(90)) // sessions resume first
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.freeGB = await Task.detached { Self.readFreeGB() }.value
                if tick % Self.sweepTicks == 0 { await self.measure() }
                tick += 1
                self.warn()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    private func url(_ model: AppModel) -> URL { model.store.url.deletingLastPathComponent().appending(path: "disk-usage.json") }

    private func save() {
        guard let model, let data = try? JSONEncoder().encode(Saved(projects: projects, alerts: alerts)) else { return }
        try? data.write(to: url(model), options: .atomic)
    }

    private func measure() async {
        guard let model else { return }
        let home = NSHomeDirectory()
        let paths = Set(model.deck.projects.map(\.path)).filter { $0 != "/" && !Git.samePath($0, home) && FileManager.default.fileExists(atPath: $0) }
        projects = projects.filter { paths.contains($0.key) }
        for path in paths.sorted() {
            var changed = false
            if model.deck.settings.load.worktreeCleanup, !AppModel.isDemo {
                let usage = usage(of: path, model: model)
                let removed = await Task.detached(priority: .utility) {
                    WorktreeCleanup.repositories(in: path).flatMap { WorktreeCleanup.sweep(repo: $0, usage: usage, workingFolders: Self.workingFolders) }
                }.value
                if !removed.isEmpty {
                    changed = true
                    let names = removed.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
                    model.logAgent("ClaudeDeck", inbound: false, "removed \(removed.count) merged worktrees of \(URL(fileURLWithPath: path).lastPathComponent): \(names)")
                }
            }
            var disk = projects[path] ?? ProjectDisk()
            disk.worktrees = await Task.detached(priority: .utility) { WorktreeCleanup.count(in: path) }.value
            let due = changed || disk.measuredAt.map { Date().timeIntervalSince($0) > Self.sizeAge } ?? true
            if due, LoadController.shared.level != .overloaded,
               let bytes = await Task.detached(priority: .background, operation: { Self.readSize(path) }).value {
                disk.bytes = bytes
                disk.measuredAt = Date()
            }
            if projects[path] != disk { projects[path] = disk }
        }
        freeGB = await Task.detached { Self.readFreeGB() }.value
        save()
    }

    /// Read again for each project, right before its sweep.
    private func usage(of path: String, model: AppModel) -> WorktreeCleanup.Usage {
        var usage = WorktreeCleanup.Usage()
        for session in model.deck.sessions {
            guard let project = model.deck.project(session.projectID) else { continue }
            if let dir = session.workingDirectory { usage.sessionFolders.append(dir) }
            if let name = session.worktreeName { usage.sessionFolders.append(project.path + "/.claude/worktrees/" + name) }
            guard let status = model.hookStatuses[session.id], model.terminals.isRunning(session.id) else { continue }
            if let cwd = status.cwd { usage.sessionFolders.append(cwd) }
            if project.path == path, status.backgroundTasks?.contains(where: { ["subagent", "workflow"].contains($0.type) }) == true {
                usage.agentsRunning = true
            }
        }
        return usage
    }

    private func warn() {
        guard let model else { return }
        let settings = model.deck.settings.load
        let before = alerts
        let started = alerts.update(freeGB: freeGB, projects: projects, settings: settings)
        if alerts != before { save() }
        guard !started.isEmpty, settings.diskNotify, model.deck.settings.notifications else { return }
        var lines: [String] = []
        if started.contains(.free), let freeGB { lines.append(String(localized: "Only \(Int(freeGB)) GB free on the disk")) }
        let over = projects.filter { started.contains(.worktrees($0.key)) || started.contains(.size($0.key)) }
            .sorted { ($0.value.bytes ?? 0) > ($1.value.bytes ?? 0) }
        for (path, disk) in over.prefix(5) { lines.append(name(path, model) + ": " + Self.text(disk)) }
        if over.count > 5 { lines.append(String(localized: "and \(over.count - 5) more projects")) }
        let title = started.contains(.free) ? String(localized: "The disk is almost full") : String(localized: "Projects take a lot of disk space")
        let body = lines.joined(separator: "\n")
        onNotice?(title, body)
        model.remote.pushNotice(title: title, body: body, collapseID: "disk", threadID: "disk")
    }

    private func name(_ path: String, _ model: AppModel) -> String {
        model.deck.projects.first { $0.path == path }?.name ?? URL(fileURLWithPath: path).lastPathComponent
    }

    /// "3 worktrees, 34 GB"
    static func text(_ disk: ProjectDisk) -> String {
        var parts: [String] = []
        if disk.worktrees > 0 { parts.append(String(localized: "\(disk.worktrees) worktrees")) }
        if let bytes = disk.bytes { parts.append(bytes.formatted(.byteCount(style: .file))) }
        return parts.joined(separator: ", ")
    }

    // MARK: Reading

    nonisolated static func readFreeGB() -> Double? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map { Double($0) / ProjectDisk.gb }
    }

    nonisolated static func readSize(_ path: String) -> Int64? {
        // du exits 1 when one file can't be read; its total is still there.
        guard let out = output("/usr/bin/du", ["-skx", path]), let kb = Int64(out.prefix { $0.isNumber }) else { return nil }
        return kb * 1024
    }

    /// Every process's working folder; nil when they can't be read.
    nonisolated static func workingFolders() -> [String]? {
        guard let out = output("/usr/sbin/lsof", ["-a", "-d", "cwd", "-Fn"]) else { return nil }
        let folders = out.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
        return folders.isEmpty ? nil : folders
    }

    private nonisolated static func output(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.qualityOfService = .background
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// A project's worktrees and size in the sidebar: shown once it has worktrees or reaches half the
/// size limit, orange at a limit.
struct ProjectDiskBadge: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        let settings = model.deck.settings.load
        if let disk = DiskController.shared.disk(of: project),
           disk.worktrees > 0 || (disk.sizeGB ?? 0) >= Double(settings.maxProjectGB) / 2 {
            HStack(spacing: 2) {
                if disk.worktrees > 0 {
                    Image(systemName: "square.stack.3d.up")
                    Text(verbatim: "\(disk.worktrees)")
                }
                if let bytes = disk.bytes { Text(verbatim: bytes.formatted(.byteCount(style: .file, allowedUnits: [.mb, .gb, .tb]))) }
            }
            .sidebarFont(.caption2)
            .monospacedDigit()
            .foregroundStyle(disk.isOver(settings) ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
            .lineLimit(1)
            .fixedSize()
            .help(String(localized: "On disk: \(DiskController.text(disk))"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: DiskController.text(disk)))
        }
    }
}

/// Settings › Resources › Disk.
struct DiskSettingsSection: View {
    @Environment(AppModel.self) private var model

    private func binding<T>(_ path: WritableKeyPath<LoadSettings, T>) -> Binding<T> {
        Binding(get: { model.deck.settings.load[keyPath: path] },
                set: { value in model.mutate(userInitiated: false) { $0.settings.load[keyPath: path] = value } })
    }

    var body: some View {
        let settings = model.deck.settings.load
        Section("Disk") {
            Toggle("Remove finished worktrees", isOn: binding(\.worktreeCleanup))
            Text("Worktrees that Claude made in a project (.claude/worktrees) are deleted once their work is merged, nothing in them is uncommitted, and they haven't been used for 6 hours. Their branches stay.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Notify me about disk space", isOn: binding(\.diskNotify))
            Stepper(value: binding(\.maxWorktrees), in: LoadSettings.worktreeRange) {
                Text("When a project has \(settings.maxWorktrees) worktrees")
            }
            Stepper(value: binding(\.maxProjectGB), in: LoadSettings.projectGBRange, step: 5) {
                Text("When a project reaches \(settings.maxProjectGB) GB")
            }
            Stepper(value: binding(\.minFreeGB), in: LoadSettings.freeGBRange, step: 5) {
                if let free = DiskController.shared.freeGB {
                    Text("When less than \(settings.minFreeGB) GB is free (now: \(Int(free)) GB)")
                } else {
                    Text("When less than \(settings.minFreeGB) GB is free")
                }
            }
        }
    }
}
