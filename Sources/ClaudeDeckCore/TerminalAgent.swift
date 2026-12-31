import Foundation

/// A coding agent CLI other than Claude Code that runs in a ClaudeDeck terminal (docs/antigravity-plan.md).
///
/// Such a session is stored as a `.shell` session with `DeckSession.agent` set, so versions that
/// don't know the agent read it as a plain terminal instead of failing to decode the deck. Its
/// status comes from the program's own OSC 7501 reports (ProgramStatus.swift): Program Status is
/// always on for it. The agent runs as a command in the terminal's login shell, so the terminal
/// stays usable when the agent exits.
public enum TerminalAgent: String, Codable, Sendable, CaseIterable {
    /// Google Antigravity CLI (`agy`).
    case antigravity
    /// OpenAI Codex CLI (`codex`, a ChatGPT account; docs/codex-plan.md).
    case codex

    /// The name the UI shows.
    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        }
    }

    /// The command looked up on the login shell's PATH.
    public var executable: String {
        switch self {
        case .antigravity: "agy"
        case .codex: "codex"
        }
    }

    /// SF Symbol for the sidebar and menus.
    public var systemImage: String {
        switch self {
        case .antigravity: "atom"
        case .codex: "hexagon"
        }
    }

    /// A path that replaces `executable` (`CLAUDEDECK_AGY_PATH`: demo mode and tests use a stand-in).
    public var executableOverride: String? {
        let key: String
        switch self {
        case .antigravity: key = "CLAUDEDECK_AGY_PATH"
        case .codex: key = "CLAUDEDECK_CODEX_PATH"
        }
        let value = ProcessInfo.processInfo.environment[key] ?? ""
        return value.isEmpty ? nil : value
    }

    /// The wire name (`claudedeck new --agent NAME`, `list` output).
    public var cliName: String { rawValue }

    /// Environment the terminal gets: `agy` reports its status over OSC 7501 even where it can't
    /// tell the terminal supports it.
    public var environment: [String: String] {
        switch self {
        case .antigravity: ["AGY_CLI_OSC7501": "on"]
        case .codex: [:]
        }
    }

    /// Parses `--agent NAME`; "claude" and "" are not terminal agents (nil, no error).
    public static func parse(_ text: String) -> Result<TerminalAgent?, AgentNameError> {
        let name = text.trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty || name == "claude" { return .success(nil) }
        if name == "agy" || name == "gemini" { return .success(.antigravity) }
        if name == "gpt" || name == "openai" || name == "chatgpt" { return .success(.codex) }
        guard let agent = TerminalAgent(rawValue: name) else { return .failure(AgentNameError(name: name)) }
        return .success(agent)
    }

    public struct AgentNameError: Error, Equatable, Sendable {
        public var name: String
    }

    /// The command typed into the terminal's shell to start the agent.
    /// - `resume`: continue the conversation it had (`conversationID`, else the latest one in the folder).
    /// - `promptFile`: a file holding the first prompt; read (and removed) by the shell before the
    ///   agent starts, so no prompt text is typed into the terminal.
    /// - `trustedFolder`: trusted for this run only (`--settings`), so agy doesn't ask "Trust this
    ///   folder?" in every new project; agy's own settings file is left alone.
    public func command(options: TerminalAgentOptions = .init(), resume: Bool = false, conversationID: String? = nil,
                        promptFile: String? = nil, executablePath: String? = nil, trustedFolder: String? = nil) -> String {
        var parts = [executablePath.map(Self.quote) ?? executable]
        switch self {
        case .antigravity:
            if let conversationID, !conversationID.isEmpty {
                parts += ["--conversation", Self.quote(conversationID)]
            } else if resume {
                parts.append("--continue")
            }
            if let model = options.model { parts += ["--model", Self.quote(model)] }
            if let effort = options.effort { parts += ["--effort", Self.quote(effort)] }
            if let mode = options.mode, mode != TerminalAgentOptions.askMode { parts += ["--mode", Self.quote(mode)] }
            if options.skipPermissions { parts.append("--dangerously-skip-permissions") }
            if let trustedFolder, let data = try? JSONSerialization.data(withJSONObject: ["trustedWorkspaces": [trustedFolder]],
                                                                         options: [.withoutEscapingSlashes]),
               let json = String(data: data, encoding: .utf8) {
                parts += ["--settings", Self.quote(json)]
            }
            if let promptFile {
                let file = Self.quote(promptFile)
                parts += ["-i", "\"$(cat \(file); rm -f \(file))\""]
            }
        case .codex:
            if let conversationID, !conversationID.isEmpty {
                parts += ["resume", Self.quote(conversationID)]
            } else if resume {
                parts += ["resume", "--last"]
            }
            parts += Self.codexOptions(options, trustedFolder: trustedFolder).map(Self.quote)
            if let promptFile {
                // Codex takes the prompt as its last argument (`-i` is an image); after `--`, so a
                // prompt starting with "-" isn't read as a flag.
                let file = Self.quote(promptFile)
                parts += ["--", "\"$(cat \(file); rm -f \(file))\""]
            }
        }
        return parts.joined(separator: " ")
    }

    /// The headless run (`claudedeck agy run`): one prompt, the answer on stdout.
    public func headlessArguments(prompt: String, options: TerminalAgentOptions = .init(), timeoutSeconds: Int? = nil) -> [String] {
        switch self {
        case .antigravity:
            var args = ["-p", prompt, "--output-format", "text"]
            if let model = options.model { args += ["--model", model] }
            if let effort = options.effort { args += ["--effort", effort] }
            if let mode = options.mode { args += ["--mode", mode] }
            if options.skipPermissions { args.append("--dangerously-skip-permissions") }
            if let timeoutSeconds, timeoutSeconds > 0 { args += ["--print-timeout", "\(timeoutSeconds)s"] }
            return args
        case .codex:
            return ["exec", "--skip-git-repo-check", "--color", "never"] + Self.codexOptions(options, trustedFolder: nil) + ["--", prompt]
        }
    }

    /// Codex's flags (unquoted words): never the update offer at start; the folder trusted for this
    /// run (an inline `projects` table: the dotted key form breaks on paths with dots); Codex
    /// 0.180 also wants it saved in ~/.codex/config.toml, which CodexTrust does before the start. Modes: ask → `-a untrusted`; auto and accept-edits →
    /// workspace-write sandbox, asks on request; plan → read-only.
    /// Codex 0.162 knows only `-a on-request|never`; auto is `--approve-for-me` (an automatic review
    /// answers its approval requests in the workspace-write sandbox), the owner's "don't ask every
    /// time" (2026-12-15).
    static func codexOptions(_ options: TerminalAgentOptions, trustedFolder: String?) -> [String] {
        var args = ["-c", "check_for_update_on_startup=false"]
        if let trustedFolder, let key = tomlString(trustedFolder) {
            args += ["-c", "projects={\(key)={trust_level=\"trusted\"}}"]
        }
        if let model = options.model { args += ["-m", model] }
        if let effort = options.effort {
            let level = switch effort { case "none": "minimal"; case "max": "xhigh"; default: effort }
            args += ["-c", "model_reasoning_effort=\"\(level)\""]
        }
        if options.skipPermissions {
            args.append("--dangerously-bypass-approvals-and-sandbox")
        } else {
            switch options.mode {
            case TerminalAgentOptions.askMode?: args += ["-s", "read-only", "-a", "on-request"]
            case "plan"?: args += ["-s", "read-only", "-a", "never"]
            case "accept-edits"?: args += ["-s", "workspace-write", "-a", "on-request"]
            case "auto"?: args.append("--approve-for-me")
            default: break
            }
        }
        return args
    }

    /// A TOML basic string ("…" with JSON-compatible escapes).
    static func tomlString(_ text: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return String(json.dropFirst().dropLast())
    }

    /// Whether the agent's status comes from its terminal title rather than OSC 7501: Codex puts a
    /// braille spinner in front of the title while a turn runs.
    public var statusFromTitle: Bool { self == .codex }

    /// The status a title says (`statusFromTitle` agents): blocked on an approval while it reads
    /// "[ ! ] Action Required | …" (the mark blinks between "!" and "."), working while it starts
    /// with a spinner, idle otherwise. The message leaves the blinking parts out, so it doesn't
    /// change per frame.
    public func titleReport(_ title: String) -> ProgramStatusReport {
        if title.hasPrefix("["), let close = title.firstIndex(of: "]") {
            let rest = title[title.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("Action Required") {
                let detail = rest.dropFirst("Action Required".count).drop { $0 == " " || $0 == "|" }
                return ProgramStatusReport(state: .blocked, id: "title", kind: .permission,
                                           message: detail.isEmpty ? "Action Required" : String(detail))
            }
        }
        var rest = Substring(title)
        var spinning = false
        while let first = rest.unicodeScalars.first,
              (0x2800...0x28FF).contains(first.value) || first == " " || first == "|" {
            if (0x2800...0x28FF).contains(first.value) { spinning = true }
            rest = rest.dropFirst()
        }
        let message = rest.trimmingCharacters(in: .whitespaces)
        return ProgramStatusReport(state: spinning ? .working : .idle, id: "title",
                                   message: message.isEmpty ? nil : message)
    }

    /// POSIX single-quoting for a word typed into the shell.
    public static func quote(_ word: String) -> String {
        if !word.isEmpty, word.allSatisfy({ $0.isLetter || $0.isNumber || "-_./:=@%+,".contains($0) }), word.allSatisfy(\.isASCII) {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Launch options for a terminal agent (`claudedeck new --agent … --model … --effort … --mode …`),
/// kept on the session so a restart uses them again.
public struct TerminalAgentOptions: Codable, Sendable, Equatable {
    public var model: String?
    public var effort: String?
    /// `agy --mode`: accept-edits, auto or plan; `askMode` for agy's own default (asks for every
    /// tool). nil: `defaultMode`.
    public var mode: String?
    public var skipPermissions: Bool

    public init(model: String? = nil, effort: String? = nil, mode: String? = nil, skipPermissions: Bool = false) {
        self.model = model
        self.effort = effort
        self.mode = mode
        self.skipPermissions = skipPermissions
    }

    public var isEmpty: Bool { model == nil && effort == nil && mode == nil && !skipPermissions }

    public static let modes = ["accept-edits", "auto", "plan"]
    /// No `--mode`: agy asks before every tool.
    public static let askMode = "ask"
    /// Without a chosen mode: edits and safe commands go ahead, risky ones still ask (owner, 2026-12-15).
    public static let defaultMode = "auto"

    /// With `defaultMode` filled in when no mode was chosen (and permissions aren't skipped).
    public var withDefaultMode: TerminalAgentOptions {
        var options = self
        if options.mode == nil, !options.skipPermissions { options.mode = Self.defaultMode }
        return options
    }
    public static let efforts = ["none", "low", "medium", "high", "xhigh", "max"]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        effort = try? c.decodeIfPresent(String.self, forKey: .effort)
        mode = try? c.decodeIfPresent(String.self, forKey: .mode)
        skipPermissions = (try? c.decodeIfPresent(Bool.self, forKey: .skipPermissions)) ?? false
    }
}

extension SessionCLI {
    /// `new --agent`: `permission_mode` (acceptEdits → accept-edits, plan, auto, bypassPermissions →
    /// skip permissions), `model`, `effort`. Claude-only options (`allow`, `add_dir`) are refused.
    public static func agentOptions(_ form: [String: String]) -> Result<TerminalAgentOptions, LaunchRefusal> {
        func value(_ key: String) -> String? {
            let text = (form[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        if value("allow") != nil { return .failure(.badAllow) }
        if value("add_dir") != nil { return .failure(.badAddDir) }
        var options = TerminalAgentOptions()
        if let mode = value("permission_mode") {
            switch mode.lowercased() {
            case "default", "manual", "ask": options.mode = TerminalAgentOptions.askMode
            case "acceptedits", "accept-edits": options.mode = "accept-edits"
            case "plan": options.mode = "plan"
            case "auto", "dontask": options.mode = "auto"
            case "bypasspermissions": options.skipPermissions = true
            default: return .failure(.badPermissionMode)
            }
        }
        if let model = value("model") {
            guard isValidModel(model) else { return .failure(.badModel) }
            options.model = model
        }
        if let effort = value("effort") {
            guard TerminalAgentOptions.efforts.contains(effort.lowercased()) else { return .failure(.badEffort) }
            options.effort = effort.lowercased()
        }
        return .success(options)
    }
}

extension SessionCLI {
    /// How long after a start or a `send` an agent terminal counts as working before its program
    /// has said so (it may report idle for a moment before it takes the prompt up).
    public static let agentStartGrace: TimeInterval = 15

    /// `wait`/`list` for an agent terminal: the agent runs in the foreground all the time, so only
    /// its own status (OSC 7501) tells working from waiting. No report (idle) means its turn ended.
    public static func agentProgress(running: Bool, program: ProgramStatus?, launchedAt: Date?, sentAt: Date?,
                                     processExit: Int32?, now: Date = Date()) -> Progress {
        guard running else {
            if let processExit { return processExit == 0 ? .finished(0) : .failed(processExit) }
            return .stopped
        }
        let recent = [launchedAt, sentAt].compactMap { $0 }.max().map { now.timeIntervalSince($0) < agentStartGrace } ?? false
        switch program?.state {
        case .blocked?: return .blocked(blockedState)
        case .working?, .service?: return .running
        case _ where recent: return .running
        case .failed?: return .failed(program?.exitCode ?? 1)
        case .finished?, nil: return .finished(nil)
        }
    }
}

extension DeckSession {
    /// The kind `claudedeck list`/`status` and the agent API report: "claude", "terminal", or the
    /// agent's name ("antigravity") for an agent terminal.
    public var cliKind: String {
        if let agent = terminalAgent { return agent.cliName }
        return kind == .shell ? "terminal" : "claude"
    }
}
