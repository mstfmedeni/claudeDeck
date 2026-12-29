import ClaudeDeckCore
import Foundation
import ServiceManagement

/// The Mac's Settings for a paired phone (RemoteSettings.swift): what each category shows and how
/// a change from the phone is applied. Every setter is the one the Settings window uses, side
/// effects included (refreshing the agent API, the remote host, iCloud sync…).
///
/// Left out on purpose, so the phone can neither leak nor lock itself out:
/// - secrets (write-only exceptions: the xAI key and agent webhooks): the ServerPlan token, the remote password, the local API token, the
///   APNs key, pairing codes and the Duet relay key (rows say only whether one is set);
/// - the phone's own link: "Let my other Macs see…" (remote host) and the local network switch;
/// - logins and file pickers that need the Mac's screen (adding Claude accounts, Codex, APNs .p8);
/// - destructive one-offs: New Key, Forget Pairing, Uninstall hooks, Disconnect
///   ServerPlan, Revoke Duet connections.
@MainActor
struct RemoteSettingsCatalog {
    let model: AppModel

    struct Entry {
        let item: RemoteSettingItem
        /// nil: read-only. Returns why the change wasn't made, if it wasn't.
        let apply: ((RemoteSettingValue) -> String?)?
    }

    struct SectionSpec {
        var title: String?
        var footer: String?
        var entries: [Entry]
    }

    struct CategorySpec {
        let category: SettingsCategory
        let sections: [SectionSpec]
    }

    // MARK: Form and apply

    func form() -> RemoteSettingsForm {
        RemoteSettingsForm(categories: categories().map { spec in
            RemoteSettingsCategory(
                id: spec.category.rawValue,
                title: Self.title(spec.category),
                symbol: spec.category.symbol,
                tint: Self.tint(spec.category),
                sections: spec.sections.map { section in
                    RemoteSettingsGroup(title: section.title, footer: section.footer, items: section.entries.map(\.item))
                }
            )
        })
    }

    /// Applies one change; nil when it was made.
    func apply(key: String, value: RemoteSettingValue) -> String? {
        let entries = categories().flatMap { $0.sections.flatMap(\.entries) }
        guard let entry = entries.first(where: { $0.item.id == key }), let apply = entry.apply else {
            return String(localized: "This setting can only be changed on the Mac.")
        }
        guard entry.item.enabled else { return String(localized: "This setting can't be changed right now.") }
        return apply(value)
    }

    func categories() -> [CategorySpec] {
        [
            CategorySpec(category: .general, sections: general()),
            CategorySpec(category: .sidebar, sections: sidebar()),
            CategorySpec(category: .sessions, sections: sessions()),
            CategorySpec(category: .accounts, sections: accounts()),
            CategorySpec(category: .terminals, sections: terminals()),
            CategorySpec(category: .notifications, sections: notifications()),
            CategorySpec(category: .agents, sections: agents()),
            CategorySpec(category: .codingAgents, sections: codingAgents()),
            CategorySpec(category: .resources, sections: resources()),
            CategorySpec(category: .remote, sections: remote()),
            CategorySpec(category: .duet, sections: duet()),
            CategorySpec(category: .serverPlan, sections: serverPlan()),
            CategorySpec(category: .simulators, sections: simulators()),
            CategorySpec(category: .iCloud, sections: iCloud()),
            CategorySpec(category: .claudeCode, sections: claudeCode()),
        ]
    }

    // MARK: General

    private func general() -> [SectionSpec] {
        let settings = model.deck.settings
        var startup: [Entry] = [
            choice("general.openOn", String(localized: "Open on"), current: InboxOpenOn(rawValue: UserDefaults.windowState.string(forKey: InboxOpenOn.key) ?? "") ?? .lastUsed,
                   options: InboxOpenOn.allCases.map { ($0, $0.title) },
                   caption: String(localized: "What the main window shows when ClaudeDeck starts: the view you used last, your sessions, or the Owner Inbox. ⌘⇧I switches at any time.")) {
                UserDefaults.windowState.set($0.rawValue, forKey: InboxOpenOn.key)
            },
            toggle("general.launchAtLogin", String(localized: "Launch ClaudeDeck at login"), SMAppService.mainApp.status == .enabled) { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            },
            setting("general.confirmQuit", String(localized: "Ask before quitting (⌘Q while terminals are open)"), \.confirmQuit, userInitiated: true),
            setting("general.hideDockWhenClosed", String(localized: "Hide from the Dock when the window is closed (menu bar only)"), \.hideDockWhenClosed,
                    caption: String(localized: "Closing the window (X) doesn't stop any session; the app keeps running in the menu bar."), userInitiated: true),
        ]
        if SMAppService.mainApp.status == .requiresApproval {
            startup.insert(note("general.loginApproval", String(localized: "Waiting for approval in System Settings › General › Login Items.")), at: 2)
        }
        var sections = [
            SectionSpec(title: String(localized: "Appearance"), entries: [
                choice("general.theme", String(localized: "Theme"), current: settings.theme,
                       options: AppTheme.allCases.map { ($0, $0.title) }) { model.setTheme($0) },
                choice("general.language", String(localized: "Language"), current: AppLanguage.current,
                       options: AppLanguage.allCases.map { ($0, $0.title) },
                       caption: String(localized: "The new language shows after ClaudeDeck restarts.")) { $0.apply() },
            ]),
            SectionSpec(title: String(localized: "Startup and Quit"), entries: startup),
        ]
        let updater = AppUpdater.shared
        if updater.isAvailable {
            var rows: [Entry] = [
                toggle("general.autoCheck", String(localized: "Check for updates automatically"), updater.automaticallyChecks) {
                    updater.automaticallyChecks = $0
                    return nil
                },
                toggle("general.autoInstall", String(localized: "Install updates automatically"), AppUpdater.autoInstall,
                       caption: String(localized: "Downloads updates in the background and relaunches into them when you're away. Sessions kept in the background helper keep running; while others are open, the update waits."),
                       enabled: updater.automaticallyChecks) {
                    AppUpdater.autoInstall = $0
                    return nil
                },
                info("general.version", String(localized: "Version"), Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"),
                action("general.checkUpdates", String(localized: "Check for Updates…"), enabled: updater.canCheckForUpdates) { updater.checkForUpdates() },
            ]
            if updater.updateReady {
                rows.append(action("general.installNow", String(localized: "Install Now"),
                                   caption: String(localized: "An update is downloaded and installs at a quiet moment.")) { updater.installUpdateNow() })
            }
            sections.append(SectionSpec(title: String(localized: "Updates"), entries: rows))
        }
        return sections
    }

    // MARK: Sidebar

    private func sidebar() -> [SectionSpec] {
        let defaults = UserDefaults.standard
        let step = defaults.integer(forKey: SidebarStyle.scaleKey)
        let range = SidebarStyle.range
        return [SectionSpec(title: String(localized: "Sidebar"), entries: [
            stepper("sidebar.textSize", "\(String(localized: "Text Size")): \(Int((SidebarStyle.scale(step) * 100).rounded())) %",
                    value: Double(step), range: Double(range.lowerBound)...Double(range.upperBound), step: 1) {
                defaults.set(Int($0), forKey: SidebarStyle.scaleKey)
            },
            choice("sidebar.density", String(localized: "Rows"), current: defaults.integer(forKey: SidebarStyle.densityKey),
                   options: [(0, String(localized: "Normal")), (1, String(localized: "Compact")), (2, String(localized: "Tight"))]) {
                defaults.set($0, forKey: SidebarStyle.densityKey)
            },
        ])]
    }

    // MARK: Sessions

    private func sessions() -> [SectionSpec] {
        let settings = model.deck.settings
        var quit: [Entry] = [
            toggle("sessions.keepRunning", String(localized: "Keep sessions running when ClaudeDeck quits"), settings.keepSessionsRunning,
                   caption: String(localized: "New sessions run in a small background helper and keep running when ClaudeDeck quits, crashes or updates. At launch ClaudeDeck reattaches to them, with their recent output, instead of resuming them. Sessions already open stay as they are. Restarting the Mac or logging out still ends them.")) {
                model.setKeepSessionsRunning($0)
                return nil
            },
        ]
        if model.ptyd.isConnected {
            let autoRestart = UserDefaults.standard.object(forKey: PtydController.autoRestartKey) as? Bool ?? true
            quit.append(toggle("sessions.ptydAutoRestart", String(localized: "Restart an outdated helper when its sessions are quiet"), autoRestart,
                               caption: String(localized: "The session helper updates itself with ClaudeDeck without interrupting its sessions. A helper from an older version can't: it needs one restart, which resumes its sessions. With this on, ClaudeDeck does it when nothing is happening in them.")) { on in
                UserDefaults.standard.set(on, forKey: PtydController.autoRestartKey)
                if on { model.ptyd.scheduleQuietRestart() }
                return nil
            })
        }
        let liveTokens = settings.liveCompactTokens
        return [
            SectionSpec(title: String(localized: "When ClaudeDeck Quits"), entries: quit),
            SectionSpec(title: String(localized: "At Launch"), entries: [
                setting("sessions.resumeOnLaunch", String(localized: "Resume open sessions at launch"), \.resumeOnLaunch, userInitiated: true),
                setting("sessions.compactOnResume", String(localized: "Run /compact on large resumed sessions"), \.compactOnResume, userInitiated: true),
                stepper("sessions.compactThreshold", String(localized: "Compact threshold: context above \(settings.compactThresholdTokens / 1000)K tokens"),
                        value: Double(settings.compactThresholdTokens), range: 50_000...1_000_000, step: 25_000, enabled: settings.compactOnResume) { value in
                    model.mutate { $0.settings.compactThresholdTokens = Int(value) }
                },
                setting("sessions.keepRemoteControlOff", String(localized: "Keep Remote Control off"), \.keepRemoteControlOff,
                        caption: String(localized: "A resumed session that had Claude Code's Remote Control on comes back with it on (claude --resume reconnects it, whatever remoteControlAtStartup says). ClaudeDeck turns it off again, once, right after the resume. Turned on by hand with /remote-control, it stays on until the next resume."),
                        userInitiated: true),
            ]),
            SectionSpec(title: String(localized: "Auto-Compact"), entries: [
                stepper("sessions.liveCompact", liveTokens > 0 ? String(localized: "Live auto-compact: context above \(liveTokens / 1000)K tokens")
                                                               : String(localized: "Live auto-compact: off"),
                        value: Double(liveTokens), range: 0...1_000_000, step: 10_000,
                        caption: String(localized: "When a running session's turn ends over this, it is asked to update docs/HANDOFF.md, then gets /compact and the continue message. Once per crossing. Standing agents (ReleaseGate, DesignGate, IdeaScout, ASO, ServerPlan, claudeDeck, AppFactory) use 90K; a project's preset (claudedeck preset set --compact-at) overrides both.")) { value in
                    model.mutate { $0.settings.liveCompactTokens = Int(value) }
                },
            ]),
            SectionSpec(title: String(localized: "Continue Message"), entries: [
                text("sessions.continueMessage", String(localized: "Message"), settings.continueMessage, placeholder: String(localized: "Continue where you left off.")) { text in
                    model.mutate { $0.settings.continueMessage = text }
                },
                choice("sessions.continueAll", String(localized: "Send it to"), current: settings.continueAllOnResume,
                       options: [(false, String(localized: "Interrupted sessions only")), (true, String(localized: "All resumed sessions"))],
                       caption: settings.continueAllOnResume
                           ? String(localized: "Every session that comes back at launch gets this message, also one that was waiting on you (your turn, a question, a permission).")
                           : String(localized: "Only sessions that were working when ClaudeDeck quit (or crashed) get this message. Sessions waiting on you (your turn, a question, a permission) are left as they were.")) { on in
                    model.mutate { $0.settings.continueAllOnResume = on }
                },
                setting("sessions.continueAfterLimit", String(localized: "Continue sessions when the usage limit resets"), \.continueAfterUsageLimit,
                        caption: String(localized: "A session that stopped on the Claude plan's usage limit gets this message once, when the limit resets."), userInitiated: true),
            ]),
        ]
    }

    // MARK: Accounts

    private func accounts() -> [SectionSpec] {
        let settings = model.deck.settings
        let order = settings.accountPriority
        var rows: [Entry] = [
            note("accounts.about", String(localized: "Each Claude account is its own Claude Code login. Sessions on another account share your settings, skills, plugins, MCP servers and conversations; when an account hits its usage limit, a session can move to another one and continue the same conversation. ClaudeDeck never sees your password or token: you log in yourself in a terminal.")),
        ]
        for (index, id) in order.enumerated() {
            let email = id == ClaudeAccounts.defaultID ? model.defaultAccountEmail : model.accountLogins[id]
            rows.append(info("accounts.row.\(id)", "\(index + 1). \(model.accountLabel(id))", email ?? "—"))
            if order.count > 1 {
                if index > 0 {
                    rows.append(action("accounts.up.\(id)", String(localized: "Try this account earlier")) { model.moveAccount(id, by: -1) })
                }
                if index < order.count - 1 {
                    rows.append(action("accounts.down.\(id)", String(localized: "Try this account later")) { model.moveAccount(id, by: 1) })
                }
            }
            if id != ClaudeAccounts.defaultID, let account = settings.account(id) {
                rows.append(removeAccount(account))
            }
        }
        var sections = [SectionSpec(title: String(localized: "Accounts"),
                                    footer: String(localized: "Adding an account and logging in happen on the Mac (Settings › Accounts). Removing one works here too."),
                                    entries: rows)]
        guard model.hasOtherAccounts else { return sections }
        let accountOptions = order.map { ($0, model.accountLabel($0)) }
        let modeCaption = switch settings.accountSwitchMode {
        case .off: String(localized: "The session waits for its own limit to reset (and gets the continue message then, if that's on).")
        case .notify: String(localized: "You get a notification with a Switch Account button; the session waits until you choose.")
        case .auto: String(localized: "The session ends and resumes the same conversation on the first account with room, in the same pane. If it was working, it's told to continue. When every account is at its limit it waits for the first reset.")
        }
        sections.append(SectionSpec(title: nil, entries: [
            choice("accounts.newSessions", String(localized: "New sessions start on"), current: settings.newSessionAccount,
                   options: accountOptions + [(ClaudeAccounts.autoID, String(localized: "Automatic (first with room)"))]) { id in
                model.mutate { $0.settings.newSessionAccount = id }
            },
            choice("accounts.switchMode", String(localized: "When a session hits the usage limit"), current: settings.accountSwitchMode,
                   options: [(.off, String(localized: "Wait for the reset")),
                             (.notify, String(localized: "Notify me (switch with one click)")),
                             (.auto, String(localized: "Switch to another account"))],
                   caption: modeCaption) { mode in
                model.mutate { $0.settings.accountSwitchMode = mode }
            },
            stepper("accounts.nearLimit", String(localized: "Near the limit at \(Int(settings.accountNearLimitPercent))%"),
                    value: settings.accountNearLimitPercent, range: 50...100, step: 5,
                    caption: String(localized: "An account at or above this (5-hour or weekly) is skipped for new sessions and switches while another has room. Pin a project to an account from its menu; pin a session from its Account menu. Pinned sessions never move.")) { value in
                model.mutate { $0.settings.accountNearLimitPercent = value }
            },
            choice("accounts.main", String(localized: "Main account"), current: settings.accountReserve.mainAccount, options: accountOptions) { id in
                model.mutate { $0.settings.accountReserve.mainAccount = id }
            },
            stepper("accounts.reserve", settings.accountReserve.percent > 0
                        ? String(localized: "Reserve the main account at \(Int(settings.accountReserve.percent))%")
                        : String(localized: "Reserve the main account: off"),
                    value: settings.accountReserve.percent, range: 0...100, step: 5) { value in
                model.mutate { $0.settings.accountReserve.percent = value }
            },
            text("accounts.reservedProjects", String(localized: "Reserved projects"), settings.accountReserve.projects.joined(separator: ", "), placeholder: nil,
                 caption: String(localized: "Reserved projects (comma-separated) always run on the main account and never move off it automatically. Once its 5-hour or weekly usage passes the reserve, every other session leaves it at its next message and new sessions start elsewhere; when no other account has room, nothing moves. 0 turns the reserve off.")) { text in
                model.mutate { $0.settings.accountReserve.projects = AccountReserve.parseProjects(text) }
            },
        ]))
        return sections
    }

    // MARK: Terminals & Editor

    private func terminals() -> [SectionSpec] {
        let settings = model.deck.settings
        let inboxSize = UserDefaults.windowState.object(forKey: InboxTextSize.key) as? Double ?? InboxTextSize.standard
        let width = InboxWidth(rawValue: UserDefaults.windowState.string(forKey: InboxWidth.key) ?? "") ?? .full
        return [
            SectionSpec(title: String(localized: "Terminals"), entries: [
                toggle("terminals.programStatus", String(localized: "Show Program Status in terminals"), settings.terminalProgramStatus,
                       caption: String(localized: "Plain terminals show whether their command is running, needs input, finished or failed, and land in \"Waiting for you\" when they need you. Programs can report it themselves (OSC 7501); zsh and bash also mark each command (applies when a terminal starts). Each terminal can override this from its menu.")) {
                    model.setTerminalProgramStatusDefault($0)
                    return nil
                },
            ]),
            SectionSpec(title: String(localized: "Editor"), entries: [
                setting("terminals.builtInEditor", String(localized: "Open text files in the built-in editor (double-click in the Files panel)"), \.openFilesInBuiltInEditor, userInitiated: true),
                stepper("terminals.editorFont", String(localized: "Font size: \(Int(settings.editorFontSize)) pt"),
                        value: settings.editorFontSize, range: DeckSettings.fontSizeRange, step: 1) { value in
                    model.mutate { $0.settings.editorFontSize = value }
                },
                setting("terminals.wrapLines", String(localized: "Wrap Lines"), \.editorWrapLines, userInitiated: true),
                setting("terminals.separateWindows", String(localized: "Open files in separate windows instead of tabs"), \.openFilesInSeparateWindow, userInitiated: true),
            ]),
            SectionSpec(title: String(localized: "Owner Inbox"), entries: [
                stepper("terminals.inboxTextSize", String(localized: "Text size: \(Int(inboxSize)) pt"),
                        value: inboxSize, range: InboxTextSize.range, step: 1) {
                    UserDefaults.windowState.set($0, forKey: InboxTextSize.key)
                },
                choice("terminals.inboxWidth", String(localized: "Message width"), current: width, options: InboxWidth.allCases.map { ($0, $0.title) }) {
                    UserDefaults.windowState.set($0.rawValue, forKey: InboxWidth.key)
                },
            ]),
        ]
    }

    // MARK: Notifications

    private func notifications() -> [SectionSpec] {
        let reminders = model.portfolio.reminders
        let time = String(format: "%02d:%02d", reminders.hour, reminders.minute)
        return [
            SectionSpec(title: String(localized: "Alerts"), entries: [
                setting("notifications.show", String(localized: "Show notifications (permission / question / done)"), \.notifications, userInitiated: true),
                setting("notifications.bounceDock", String(localized: "Bounce the Dock icon"), \.bounceDock, userInitiated: true),
            ]),
            SectionSpec(title: String(localized: "Portfolio"),
                        footer: String(localized: "Items in Portfolio › Waiting on you (decisions, inbox posts that need you, waits on you) older than this come back once a day as one notification, on this Mac and on paired phones. The Portfolio row shows how many."),
                        entries: [
                toggle("notifications.reminder", String(localized: "Daily reminder of what waits on you"), reminders.enabled) { on in
                    model.setPortfolioReminders { $0.enabled = on }
                    return nil
                },
                stepper("notifications.reminderDays", String(localized: "Remind after \(reminders.days) days"), value: Double(reminders.days),
                        range: Double(PortfolioReminderSettings.dayRange.lowerBound)...Double(PortfolioReminderSettings.dayRange.upperBound), step: 1) { value in
                    model.setPortfolioReminders { $0.days = Int(value) }
                },
                stepper("notifications.reminderTime", "\(String(localized: "Time")): \(time)", value: Double(reminders.hour * 60 + reminders.minute),
                        range: 0...(23 * 60 + 30), step: 30, enabled: reminders.enabled) { value in
                    let minutes = Int(value)
                    model.setPortfolioReminders { $0.hour = minutes / 60; $0.minute = minutes % 60 }
                },
            ]),
        ]
    }

    // MARK: Agents

    private func agents() -> [SectionSpec] {
        let settings = model.deck.settings
        let keySet = AgentKeychain.xaiKey?.isEmpty == false
        var list: [Entry] = [
            secret("agents.xaiKey", String(localized: "xAI API key"), isSet: keySet, placeholder: "xai-…") { AgentKeychain.setXAIKey($0) },
        ]
        if keySet {
            list.append(action("agents.xaiKey.clear", String(localized: "Remove xAI API Key"), destructive: true,
                               confirm: String(localized: "Remove xAI API Key")) { AgentKeychain.setXAIKey(nil) })
        }
        list.append(action("agents.add", String(localized: "Add Agent")) {
            model.mutate(userInitiated: false) { $0.settings.agents.append(AgentProfile(name: String(localized: "New Agent"))) }
        })
        var sections = [
            SectionSpec(title: String(localized: "Agents"),
                        footer: String(localized: "Grok bots (a system prompt and a model, through the xAI API) or any service behind a webhook. Secrets (the xAI key, a webhook's URL and Authorization header) can be replaced here but are never shown."),
                        entries: list),
        ]
        sections += model.agents.map(agentSection)
        sections += [
            SectionSpec(title: String(localized: "Approvals"),
                        footer: String(localized: "How long a ServerPlan action or a domain purchase a session asks for waits for your answer before it's refused. The session doesn't wait on it: it hears the result once you answer, and approvals are kept when ClaudeDeck restarts."),
                        entries: [
                choice("agents.approvalWait", String(localized: "Approval wait time"), current: settings.approvalWait,
                       options: [(.quarterHour, String(localized: "15 min")), (.hour, String(localized: "1 hour")), (.fourHours, String(localized: "4 hours")),
                                 (.day, String(localized: "24 hours")), (.never, String(localized: "No limit"))]) { wait in
                    model.mutate(userInitiated: false) { $0.settings.approvalWait = wait }
                },
            ]),
        ]
        var api: [Entry] = [
            toggle("agents.api", String(localized: "Local API for agents on this Mac (127.0.0.1)"), settings.agentAPIEnabled) { on in
                model.mutate(userInitiated: false) { $0.settings.agentAPIEnabled = on }
                model.agentAPI.refresh()
                return nil
            },
        ]
        if settings.agentAPIEnabled {
            api.append(number("agents.apiPort", String(localized: "Port"), Double(settings.agentAPIPort), placeholder: "47647") { value in
                let port = Int(value)
                guard (1024...65535).contains(port) else { return String(localized: "Use a port between 1024 and 65535.") }
                model.mutate(userInitiated: false) { $0.settings.agentAPIPort = port }
                model.agentAPI.refresh()
                return nil
            })
            let status = switch model.agentAPI.state {
            case .off: String(localized: "Off")
            case .listening(let port): "http://127.0.0.1:\(port)"
            case .failed(let reason): reason
            }
            api.append(info("agents.apiStatus", String(localized: "Status"), status))
        }
        sections.append(SectionSpec(title: String(localized: "Local API"), entries: api))
        guard settings.agentAPIEnabled else { return sections }
        sections.append(SectionSpec(title: String(localized: "Command-Line Tool"), entries: cliRows()))
        if settings.sessionCLIEnabled {
            sections.append(SectionSpec(title: String(localized: "Stall Watch"),
                                        footer: String(localized: "Only Claude sessions started with claudedeck new. Progress is a hook event or a new transcript line, so a long build that prints nothing to Claude can look stalled: pick enough minutes. Nudges and restarts: at most 3 per session an hour, then notifications only. Everything is in the activity log."),
                                        entries: stallRows()))
        }
        return sections
    }

    /// One agent profile, editable like the Mac's agent editor (AgentEditor). Secrets are
    /// write-only: the webhook URL (it may carry a token) and its Authorization header.
    private func agentSection(_ agent: AgentProfile) -> SectionSpec {
        let key = "agents.p.\(agent.id.uuidString)"
        let id = agent.id
        func update(_ change: @escaping (inout AgentProfile) -> Void) {
            model.mutate(userInitiated: false) { deck in
                guard let index = deck.settings.agents.firstIndex(where: { $0.id == id }) else { return }
                change(&deck.settings.agents[index])
            }
        }
        func flag(_ field: String, _ title: String, _ path: WritableKeyPath<AgentProfile, Bool>, caption: String? = nil) -> Entry {
            toggle("\(key).\(field)", title, agent[keyPath: path], caption: caption) { on in
                update { $0[keyPath: path] = on }
                return nil
            }
        }
        var rows: [Entry] = [
            checkedText("\(key).name", String(localized: "Name"), agent.name, placeholder: String(localized: "New Agent")) { text in
                let name = text.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return String(localized: "An agent needs a name.") }
                update { $0.name = name }
                return nil
            },
            text("\(key).description", String(localized: "Description"), agent.description,
                 placeholder: String(localized: "What it is and does, e.g. Grok bot: web and X search"), multiline: true) { text in
                update { $0.description = text }
            },
        ]
        let host = agent.webhookURL.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces))?.host() }
        rows.append(secret("\(key).webhook", String(localized: "Webhook URL"), isSet: agent.usesWebhook,
                           placeholder: "https://… or http://127.0.0.1:…",
                           setPlaceholder: String(localized: "Set (\(host ?? "…")); type a new one to replace it"),
                           caption: agent.usesWebhook ? nil : String(localized: "Empty: it runs on the xAI API (Grok).")) { url in
            update { $0.webhookURL = url }
        })
        if agent.usesWebhook {
            rows.append(info("\(key).runsOn", String(localized: "Runs on"), String(localized: "Webhook (\(host ?? "…"))")))
            rows.append(flag("async", String(localized: "Asynchronous (the answer comes later through the local API)"), \.async))
            let authSet = AgentKeychain.webhookAuthorization(id)?.isEmpty == false
            rows.append(secret("\(key).auth", String(localized: "Authorization header (optional)"), isSet: authSet,
                               placeholder: "Bearer … (added if you paste just the token)") { value in
                AgentKeychain.setWebhookAuthorization(value, for: id)
            })
            if authSet {
                rows.append(action("\(key).auth.clear", String(localized: "Remove Authorization Header"), destructive: true,
                                   confirm: String(localized: "Remove Authorization Header")) {
                    AgentKeychain.setWebhookAuthorization(nil, for: id)
                })
            }
            rows.append(action("\(key).toXAI", String(localized: "Run on the xAI API Instead"),
                               caption: String(localized: "Removes the webhook URL and its Authorization header."), destructive: true,
                               confirm: String(localized: "Run on the xAI API Instead")) {
                AgentKeychain.setWebhookAuthorization(nil, for: id)
                update { $0.webhookURL = nil }
            })
        } else {
            rows.append(modelRow(agent, key: key, update: update))
        }
        rows.append(flag("auto", String(localized: "Asks by itself when a session finishes a turn or waits on a permission or a question"), \.autoTrigger))
        if agent.autoTrigger {
            if agent.autoProjects.isEmpty {
                rows.append(note("\(key).noProjects", String(localized: "No project chosen: it isn't asked by itself anywhere.")))
            }
            for project in model.deck.projects {
                let projectID = project.id
                rows.append(toggle("\(key).follow.\(projectID.uuidString)", String(localized: "Follows \(project.name)"),
                                   agent.autoProjects.contains(projectID)) { on in
                    update { profile in
                        profile.autoProjects.removeAll { $0 == projectID }
                        if on { profile.autoProjects.append(projectID) }
                    }
                    return nil
                })
            }
        }
        rows.append(flag("direct", String(localized: "May type into Claude through the local API (otherwise its texts become notes)"), \.canSendDirectly))
        rows.append(flag("claudeAsk", String(localized: "Claude may ask it from its session (claudedeck-ask; the answer goes back to that session)"), \.claudeCanAsk))
        rows.append(text("\(key).prompt", String(localized: "Instructions (system prompt)"), agent.systemPrompt, placeholder: nil,
                         multiline: true) { text in
            update { $0.systemPrompt = text }
        })
        let testing = RemoteAgentEdits.testing.contains(id)
        rows.append(action("\(key).test", testing ? String(localized: "Testing…") : String(localized: "Test"),
                           caption: RemoteAgentEdits.tests[id] ?? String(localized: "Pull down to see the answer."), enabled: !testing) {
            RemoteAgentEdits.test(id, model: model)
        })
        rows.append(action("\(key).delete", String(localized: "Delete \(agent.name)"), destructive: true,
                           confirm: String(localized: "Delete \(agent.name)")) {
            AgentKeychain.setWebhookAuthorization(nil, for: id)
            model.mutate(userInitiated: false) { $0.settings.agents.removeAll { $0.id == id } }
        })
        return SectionSpec(title: agent.name, footer: nil, entries: rows)
    }

    /// The xAI model: picked from the API's list once it's loaded, typed until then.
    private func modelRow(_ agent: AgentProfile, key: String, update: @escaping (@escaping (inout AgentProfile) -> Void) -> Void) -> Entry {
        RemoteAgentEdits.loadModelsIfNeeded()
        var models = RemoteAgentEdits.models
        guard !models.isEmpty else {
            return text("\(key).model", String(localized: "Model"), agent.model, placeholder: "grok-…",
                        caption: RemoteAgentEdits.modelsError) { text in
                update { $0.model = text.trimmingCharacters(in: .whitespaces) }
            }
        }
        if !agent.model.isEmpty, !models.contains(agent.model) { models.insert(agent.model, at: 0) }
        let options = [("", String(localized: "No model picked"))] + models.map { ($0, $0) }
        return choice("\(key).model", String(localized: "Model"), current: agent.model, options: options) { picked in
            update { $0.model = picked }
        }
    }

    private func cliRows() -> [Entry] {
        let settings = model.deck.settings
        func flag(_ key: String, _ title: String, _ path: WritableKeyPath<DeckSettings, Bool>, caption: String? = nil, enabled: Bool = true) -> Entry {
            setting("agents.\(key)", title, path, caption: caption, enabled: enabled, userInitiated: false)
        }
        var rows: [Entry] = [
            toggle("agents.cli", String(localized: "Command-line tool for sessions (claudedeck)"), settings.sessionCLIEnabled) { on in
                model.mutate(userInitiated: false) { $0.settings.sessionCLIEnabled = on }
                model.installCLIScript()
                return nil
            },
        ]
        guard settings.sessionCLIEnabled else { return rows }
        rows.append(flag("typeIntoClaude", String(localized: "May type into Claude: sessions may send text to other Claude sessions"), \.sessionsMayTypeIntoClaude,
                         caption: String(localized: "Sessions and terminals started from now on can run claudedeck: list sessions, open a terminal beside themselves, type into terminals they opened, read a screen, wait for a command, notify you. Restart running sessions to give them the command. Without “May type into Claude”, text for another Claude session becomes a note.")))
        rows.append(flag("startSessions", String(localized: "Sessions may add projects and start Claude sessions"), \.sessionsMayStartSessions,
                         caption: String(localized: "claudedeck project add and claudedeck new, without asking each time: at most 5 new sessions in 10 minutes and 10 projects an hour per session, and a cap on how many run at once. Each is in the activity log and a notification. Terminals a session opened can't.")))
        if settings.sessionsMayStartSessions {
            rows.append(maxStartedStepper(String(localized: "At most \(settings.maxStartedSessions) sessions started by sessions working at once"),
                                          key: "agents.maxStarted",
                                          caption: String(localized: "Sessions started with claudedeck new count while they run, idle or working; more starts wait with new --queue. Your own sessions don't count.")))
            rows.append(flag("turnToStarter", String(localized: "Their finished turns go to the session that started them"), \.startedSessionsTurnGoesToStarter,
                             caption: String(localized: "A session started with claudedeck new that finishes its turn is marked read and doesn't notify you: the session that started it waits on it. Permission prompts and questions still come to you.")))
            rows.append(flag("bypass", String(localized: "Sessions may start sessions that skip all permission prompts (bypassPermissions)"), \.sessionsMayBypassPermissions,
                             caption: String(localized: "claudedeck new --permission-mode bypassPermissions or --allow Bash (every shell command), also from a project preset. Such a session runs commands without asking. Off: refused; sessions started that way earlier start without it.")))
        }
        rows.append(flag("closeSessions", String(localized: "Sessions may close sessions they started"), \.sessionsMayCloseSessions))
        if settings.sessionsMayCloseSessions {
            rows.append(flag("removeClosed", String(localized: "Closed sessions are removed from the list too"), \.removeClosedSessions))
            rows.append(flag("tellStarter", String(localized: "Tell the starter when a session it started is closed"), \.tellStarterOnClose,
                             caption: String(localized: "A one-line message queued for the starting Claude session, typed once it is idle. Off: only the activity log (the starter usually closed it itself).")))
        }
        rows.append(flag("autoResume", String(localized: "Resume a stopped session when a message or a decision answer arrives for it"), \.autoResumeOnDelivery,
                         caption: String(localized: "A Claude session a session stopped with claudedeck close (also one removed from the list, for 30 days) resumes its conversation when claudedeck send or your answer to its claudedeck decide question is for it, and gets that as its first message. Sessions you stopped yourself stay stopped. It waits in the start queue when the running cap or the Mac's load says so.")))
        rows.append(flag("restartTerminals", String(localized: "Sessions may restart command terminals in their own project"), \.sessionsMayRestartProjectTerminals,
                         caption: String(localized: "claudedeck restart: a session may stop and re-run the terminals with a startup command in its own project (e.g. a dev server), in the same pane, and type into them with claudedeck send. Never other projects or your Claude sessions. Terminals a session opened itself are always its own. Each restart is in the activity log.")))
        rows.append(flag("serverPlan", String(localized: "Sessions may use ServerPlan"), \.sessionsMayUseServerPlan,
                         caption: String(localized: "claudedeck server: servers, containers, logs and deploys through ClaudeDeck (sessions never get the ServerPlan token). Deploys start without asking; stopping or restarting a container, and other actions ServerPlan asks to confirm, wait for your answer here."),
                         enabled: ServerPlanController.shared.isConfigured || settings.sessionsMayUseServerPlan))
        rows.append(flag("simulators", String(localized: "Sessions may reserve simulators"), \.sessionsMayUseSimulators,
                         caption: String(localized: "claudedeck sim acquire gives a session simulators of its own (at most 4): a free one ClaudeDeck created earlier, or a new one it creates and boots. Your own simulators are never used. They're released with claudedeck sim release, or when the session ends or is closed.")))
        if settings.sessionsMayUseSimulators {
            rows.append(flag("simShutDown", String(localized: "Shut down simulators ClaudeDeck created when they're released"), \.simulatorsShutDownOnRelease))
            let minutes = settings.simulatorsIdleShutdownMinutes
            rows.append(stepper("agents.simIdle", minutes == 0 ? String(localized: "Unheld pool simulators stay booted")
                                                               : String(localized: "Shut down pool simulators nobody has held for \(minutes) min"),
                                value: Double(minutes), range: 0...240, step: 5) { value in
                model.mutate(userInitiated: false) { $0.settings.simulatorsIdleShutdownMinutes = min(max(Int(value), 0), 240) }
            })
        }
        return rows
    }

    private func stallRows() -> [Entry] {
        let stall = model.deck.settings.stallWatch
        func set(_ change: @escaping (inout StallSettings) -> Void) {
            model.mutate(userInitiated: false) { change(&$0.settings.stallWatch) }
        }
        var rows: [Entry] = [
            toggle("stall.enabled", String(localized: "Watch sessions other sessions started for stalls"), stall.enabled) { on in set { $0.enabled = on }; return nil },
        ]
        guard stall.enabled else { return rows }
        rows.append(stepper("stall.minutes", String(localized: "Stalled after \(stall.minutes) minutes without progress while working"), value: Double(stall.minutes),
                            range: Double(StallSettings.minuteRange.lowerBound)...Double(StallSettings.minuteRange.upperBound), step: 1) { value in
            set { $0.minutes = Int(value) }
        })
        rows.append(toggle("stall.errors", String(localized: "The same error 3 times in a row counts as a stall"), stall.errorRepeats > 1) { on in
            set { $0.errorRepeats = on ? 3 : 0 }
            return nil
        })
        rows.append(choice("stall.action", String(localized: "When a session stalls"), current: stall.action,
                           options: StallAction.allCases.map { ($0, $0.title) }) { action in set { $0.action = action } })
        if stall.action != .notify {
            rows.append(text("stall.nudge", String(localized: "Nudge message"), stall.nudgeMessage, placeholder: AppModel.defaultStallNudge) { text in
                set { $0.nudgeMessage = text }
            })
        }
        rows.append(toggle("stall.tellParent", String(localized: "Tell the session that started it (a message once it is idle)"), stall.tellParent) { on in
            set { $0.tellParent = on }
            return nil
        })
        return rows
    }

    private func maxStartedStepper(_ title: String, key: String, caption: String? = nil) -> Entry {
        stepper(key, title, value: Double(model.deck.settings.maxStartedSessions), range: 1...40, step: 1, caption: caption) { value in
            model.mutate(userInitiated: false) { $0.settings.maxStartedSessions = min(max(Int(value), 1), 40) }
            model.drainCLIQueueSoon()
        }
    }

    // MARK: Coding Agents

    private func codingAgents() -> [SectionSpec] {
        func use(_ agent: TerminalAgent, _ title: String, caption: String) -> Entry {
            toggle("codingAgents.\(agent.rawValue)", title, model.deck.settings.allows(agent), caption: caption) {
                model.setAgentEnabled(agent, $0)
                return nil
            }
        }
        var codex: [Entry] = [
            use(.codex, String(localized: "Use Codex"),
                caption: String(localized: "Codex sessions start from New Session menus and `claudedeck new --agent codex`; `claudedeck codex run --prompt -` runs one task headless.")),
        ]
        if model.deck.settings.allows(.codex), !model.installedAgents.contains(.codex) {
            codex.append(info("codingAgents.codexInstall", String(localized: "Not installed"), "npm install -g @openai/codex"))
        }
        if model.agentAvailable(.codex) {
            codex.append(info("codingAgents.codexAccount", String(localized: "Account"), model.codexAccountStatus ?? String(localized: "Checking…")))
            codex.append(action("codingAgents.codexRefresh", String(localized: "Refresh")) {
                model.refreshCodexAccount()
                model.codexUsage.refresh()
            })
        }
        var antigravity: [Entry] = [
            use(.antigravity, String(localized: "Use Antigravity (agy)"),
                caption: String(localized: "Off: no new Antigravity sessions from the menus, the phone or `claudedeck new --agent antigravity` / `claudedeck agy run`, and its quota is no longer read. Open Antigravity terminals stay.")),
        ]
        if model.deck.settings.allows(.antigravity), !model.installedAgents.contains(.antigravity) {
            antigravity.append(info("codingAgents.agyInstall", String(localized: "Not installed"), "brew install --cask antigravity-cli"))
        }
        return [
            SectionSpec(title: "Antigravity", entries: antigravity),
            SectionSpec(title: String(localized: "Codex (ChatGPT)"),
                        footer: String(localized: "Signing in to Codex happens on the Mac (Settings › Coding Agents)."),
                        entries: codex),
        ]
    }

    // MARK: Resources

    private func resources() -> [SectionSpec] {
        let load = LoadController.shared
        let t = load.thresholds
        let settings = model.deck.settings.load
        let cores = Double(t.cores)
        func change(_ edit: @escaping (inout LoadSettings) -> Void) {
            model.mutate(userInitiated: false) { edit(&$0.settings.load) }
            model.drainCLIQueueSoon()
        }
        func trigger(_ trigger: LoadTrigger, _ title: String, caption: String? = nil) -> Entry {
            toggle("resources.trigger.\(trigger.rawValue)", title, settings.isEnabled(trigger), caption: caption) { on in
                change { $0.setEnabled(trigger, on) }
                return nil
            }
        }
        func range(_ r: ClosedRange<Int>) -> ClosedRange<Double> { Double(r.lowerBound)...Double(r.upperBound) }
        let loadRange = (LoadSettings.overloadRange.lowerBound * cores)...(LoadSettings.overloadRange.upperBound * cores)
        let busyRange = (LoadSettings.busyRange.lowerBound * cores)...(LoadSettings.busyRange.upperBound * cores)
        let nowLoad = load.latest.map { String(format: "%.0f", $0.load1) } ?? "–"
        let free = DiskController.shared.freeGB
        return [
            SectionSpec(title: String(localized: "When should ClaudeDeck brake?"),
                        footer: String(localized: "Only when the Mac risks freezing. Any switched-on row is enough; the brake comes off by itself once every row has stayed clear for a minute."),
                        entries: [
                trigger(.pressure, String(localized: "Memory is about to run out")),
                choice("resources.pressureLevel", String(localized: "Brake when memory pressure is"), current: settings.pressureLevel,
                       options: [(.critical, String(localized: "critical")), (.warning, String(localized: "high"))],
                       enabled: settings.isEnabled(.pressure)) { level in change { $0.pressureLevel = level } },
                trigger(.swapGrowth, String(localized: "The swap file grows fast"),
                        caption: String(localized: "Only while memory is tight: the Mac is writing memory to disk faster and faster.")),
                stepper("resources.swapGrowthGB", String(localized: "more than \(String(format: "%.1f", settings.swapGrowthGB)) GB"),
                        value: settings.swapGrowthGB, range: LoadSettings.swapGBRange, step: 0.5, enabled: settings.isEnabled(.swapGrowth)) { value in
                    change { $0.swapGrowthGB = value }
                },
                stepper("resources.swapGrowthMinutes", String(localized: "within \(settings.swapGrowthMinutes) minutes"),
                        value: Double(settings.swapGrowthMinutes), range: range(LoadSettings.swapMinutesRange), step: 1, enabled: settings.isEnabled(.swapGrowth)) { value in
                    change { $0.swapGrowthMinutes = Int(value) }
                },
                trigger(.swapSize, String(localized: "The swap file is very large"),
                        caption: String(localized: "Off by default: a large swap file on its own doesn't freeze the Mac.")),
                stepper("resources.swapSizeGB", String(localized: "above \(String(format: "%.0f", settings.swapSizeGB)) GB"),
                        value: settings.swapSizeGB, range: LoadSettings.swapGBRange, step: 4, enabled: settings.isEnabled(.swapSize)) { value in
                    change { $0.swapSizeGB = value }
                },
                trigger(.compilers, String(localized: "Too many builds at once"),
                        caption: String(localized: "Each xcodebuild, swift build or Xcode build counts once, however many compiler processes it runs (usually one per core). Counts only while the load is high or memory is tight.")),
                stepper("resources.maxCompilers", String(localized: "more than \(t.overloadBuilds) builds at once"),
                        value: Double(t.overloadBuilds), range: range(LoadSettings.buildRange), step: 1, enabled: settings.isEnabled(.compilers)) { value in
                    change { $0.maxCompilers = Int(value) }
                },
                trigger(.load, String(localized: "System load stays extreme"),
                        caption: String(localized: "The number macOS reports as the load: how many tasks want to run at once. This Mac has \(t.cores) cores, so \(Int(t.overloadLoad.rounded())) is \(String(format: "%g", settings.overloadFactor)) per core. A high load alone rarely freezes it.")),
                stepper("resources.overloadLoad", String(localized: "above \(Int(t.overloadLoad.rounded()))"),
                        value: settings.overloadFactor * cores, range: loadRange, step: max(1, cores / 2), enabled: settings.isEnabled(.load)) { value in
                    change { $0.overloadFactor = value / max(1, cores) }
                },
                stepper("resources.overloadMinutes", String(localized: "for \(String(format: "%g", settings.overloadMinutes)) minutes"),
                        value: settings.overloadMinutes, range: LoadSettings.overloadMinutesRange, step: 0.5, enabled: settings.isEnabled(.load)) { value in
                    change { $0.overloadMinutes = value }
                },
                trigger(.processes, String(localized: "Too many programs running")),
                stepper("resources.maxProcesses", String(localized: "more than \(settings.maxProcesses) processes"),
                        value: Double(settings.maxProcesses), range: range(LoadSettings.processRange), step: 250, enabled: settings.isEnabled(.processes)) { value in
                    change { $0.maxProcesses = Int(value) }
                },
            ]),
            SectionSpec(title: String(localized: "What happens when braking?"), entries: [
                toggle("resources.throttle", String(localized: "Brake agents"), settings.throttle,
                       caption: String(localized: "While braking, new agent sessions wait in line, agents can't open simulators, and fewer apps are built at once. Each agent session gets one message to put heavy work off. Your own sessions are never held.")) { on in
                    change { $0.throttle = on }
                    return nil
                },
                stepper("resources.overloadedSlots", String(localized: "Builds at once while braking: \(t.overloadedBuildSlots)"),
                        value: Double(settings.overloadedBuildSlots), range: range(LoadSettings.slotRange), step: 1) { value in
                    change { $0.overloadedBuildSlots = Int(value) }
                },
                stepper("resources.busyLoad", String(localized: "Busy when the system load stays above \(Int(t.busyLoad.rounded())) for a minute (now: \(nowLoad))"),
                        value: settings.busyFactor * cores, range: busyRange, step: max(1, cores / 4)) { value in
                    change { $0.busyFactor = value / max(1, cores) }
                },
                choice("resources.busyAction", String(localized: "While busy"), current: settings.busyAction,
                       options: [(.nothing, String(localized: "Do nothing (only show it)")), (.holdStarts, String(localized: "Hold new work"))],
                       caption: settings.busyAction == .holdStarts
                           ? String(localized: "Busy means the Mac is working hard but isn't at risk. With this choice new work waits while busy: new agent sessions, simulators and extra builds. Running agents carry on and get no message. Braking (overloaded) adds fewer builds, one message to each agent and a notification to you.")
                           : String(localized: "Busy means the Mac is working hard but isn't at risk: it is only shown and nothing waits. New work waits only while braking (overloaded), which also means fewer builds, one message to each agent and a notification to you.")) { action in
                    change { $0.busyAction = action }
                },
            ]),
            SectionSpec(title: String(localized: "Limits"), entries: [
                stepper("resources.buildSlots", String(localized: "Builds at once: \(t.buildSlots)"),
                        value: Double(t.buildSlots), range: range(LoadSettings.slotRange), step: 1,
                        caption: String(localized: "At most \(t.buildSlots) apps are built at the same time; the rest wait in line.")) { value in
                    change { $0.buildSlots = Int(value) }
                },
                stepper("resources.slotHold", String(localized: "A build keeps its place for at most \(settings.maxSlotHoldMinutes) minutes"),
                        value: Double(settings.maxSlotHoldMinutes), range: range(LoadSettings.holdRange), step: 5) { value in
                    change { $0.maxSlotHoldMinutes = Int(value) }
                },
                stepper("resources.maxSimulators", String(localized: "Simulators: \(t.maxSimulators)"),
                        value: Double(t.maxSimulators), range: range(LoadSettings.simulatorRange), step: 1,
                        caption: String(localized: "Agents can open at most \(t.maxSimulators) iPhone simulators; the ones you opened count too. Reaching it doesn't brake anything else.")) { value in
                    change { $0.maxSimulators = Int(value) }
                },
                stepper("resources.pruneDays", settings.simulatorPruneDays == 0
                            ? String(localized: "Delete unused pool simulators: never")
                            : String(localized: "Delete unused pool simulators after \(settings.simulatorPruneDays) days"),
                        value: Double(settings.simulatorPruneDays), range: range(SimulatorPrune.dayRange), step: 1) { value in
                    change { $0.simulatorPruneDays = Int(value) }
                },
                maxStartedStepper(String(localized: "Agent sessions at once: \(model.deck.settings.maxStartedSessions) (now \(model.cliRunningStarted))"),
                                  key: "resources.maxStarted",
                                  caption: String(localized: "Sessions that agents start; more wait in line. Your own sessions don't count.")),
            ]),
            SectionSpec(title: String(localized: "Disk"), entries: [
                toggle("resources.worktreeCleanup", String(localized: "Remove finished worktrees"), settings.worktreeCleanup,
                       caption: String(localized: "Worktrees that Claude made in a project (.claude/worktrees) are deleted once their work is merged, nothing in them is uncommitted, and they haven't been used for 6 hours. Their branches stay.")) { on in
                    change { $0.worktreeCleanup = on }
                    return nil
                },
                toggle("resources.diskNotify", String(localized: "Notify me about disk space"), settings.diskNotify) { on in
                    change { $0.diskNotify = on }
                    return nil
                },
                stepper("resources.maxWorktrees", String(localized: "When a project has \(settings.maxWorktrees) worktrees"),
                        value: Double(settings.maxWorktrees), range: range(LoadSettings.worktreeRange), step: 1) { value in
                    change { $0.maxWorktrees = Int(value) }
                },
                stepper("resources.maxProjectGB", String(localized: "When a project reaches \(settings.maxProjectGB) GB"),
                        value: Double(settings.maxProjectGB), range: range(LoadSettings.projectGBRange), step: 5) { value in
                    change { $0.maxProjectGB = Int(value) }
                },
                stepper("resources.minFreeGB", free.map { String(localized: "When less than \(settings.minFreeGB) GB is free (now: \(Int($0)) GB)") }
                            ?? String(localized: "When less than \(settings.minFreeGB) GB is free"),
                        value: Double(settings.minFreeGB), range: range(LoadSettings.freeGBRange), step: 5) { value in
                    change { $0.minFreeGB = Int(value) }
                },
            ]),
            SectionSpec(title: String(localized: "Notifications"), entries: [
                toggle("resources.notify", String(localized: "Notify me when the brake comes on"), settings.notify,
                       caption: String(localized: "Once each time, on this Mac and on your phone, with what's behind it.")) { on in
                    change { $0.notify = on }
                    return nil
                },
                toggle("resources.alwaysShow", String(localized: "Always show the load in the sidebar"), settings.alwaysShowInSidebar,
                       caption: String(localized: "Otherwise it shows only while the Mac is busy or braking.")) { on in
                    change { $0.alwaysShowInSidebar = on }
                    return nil
                },
            ]),
            SectionSpec(title: nil, entries: [
                action("resources.restoreDefaults", String(localized: "Restore Default Limits"),
                       caption: String(localized: "Flexible settings that only brake to keep the Mac from freezing."),
                       confirm: String(localized: "Restore Default Limits")) {
                    model.mutate(userInitiated: false) { deck in
                        deck.settings.load = deck.settings.load.restoringDefaults()
                        deck.settings.maxStartedSessions = SessionCLI.maxRunningStarted
                    }
                    model.drainCLIQueueSoon()
                },
            ]),
        ]
    }

    // MARK: Remote

    private func remote() -> [SectionSpec] {
        let settings = model.deck.settings
        let remote = model.remote
        var rows: [Entry] = [
            info("remote.host", String(localized: "Let my other Macs see and answer this Mac's sessions"), settings.remoteHost ? String(localized: "On") : String(localized: "Off")),
            toggle("remote.client", String(localized: "Show another Mac's sessions in the sidebar"), settings.remoteClient) { on in
                model.mutate { $0.settings.remoteClient = on }
                remote.refresh()
                return nil
            },
        ]
        if settings.remoteHost || settings.remoteClient {
            rows.append(info("remote.password", String(localized: "Password"), remote.hasPassword ? String(localized: "Set") : String(localized: "Not set")))
        }
        if settings.remoteHost {
            rows.append(info("remote.lan", String(localized: "Also reachable on the local network (encrypted)"), settings.remoteLAN ? String(localized: "On") : String(localized: "Off")))
        }
        return [SectionSpec(title: String(localized: "Remote (Tailscale)"),
                            footer: String(localized: "This phone's own connection (hosting, the local network, the password and pairing) is changed on the Mac, so it can't cut itself off."),
                            entries: rows)]
    }

    // MARK: Duet

    private func duet() -> [SectionSpec] {
        let duet = model.duet
        let sessions = model.deck.sessions.filter { $0.kind == .claude }
        let none = "none"
        var options: [(String, String)] = [(none, String(localized: "None"))]
        for session in sessions {
            let project = model.deck.project(session.projectID)?.name ?? ""
            options.append((session.id.uuidString, project.isEmpty ? session.name : "\(project) · \(session.name)"))
        }
        return [
            SectionSpec(title: String(localized: "Claude Duet"), entries: [
                toggle("duet.enabled", String(localized: "Duet connector"), duet.config.enabled) {
                    duet.setEnabled($0)
                    return nil
                },
                info("duet.url", String(localized: "Connector URL"), DuetConnector.mcpURL(duet.config.relayURL)),
            ]),
            SectionSpec(title: String(localized: "Duet Agent"),
                        footer: String(localized: "Connections and the relay key are managed on the Mac (Settings › Duet)."),
                        entries: [
                choice("duet.agent", String(localized: "Messages go to"), current: duet.config.agentSessionID?.uuidString ?? none, options: options) { id in
                    duet.setAgentSession(UUID(uuidString: id))
                },
            ]),
        ]
    }

    // MARK: ServerPlan

    private func serverPlan() -> [SectionSpec] {
        let controller = ServerPlanController.shared
        let settings = model.deck.settings
        var rows: [Entry] = [
            info("serverPlan.address", String(localized: "Panel address"), controller.isConfigured ? controller.address : String(localized: "Not connected")),
        ]
        if let me = controller.me {
            rows.append(note("serverPlan.me", ServerPlanSettingsSection.describe(me)))
        }
        if controller.isConfigured {
            rows.append(setting("serverPlan.projectRows", String(localized: "Show matching server projects under their project"), \.serverPlanProjectRows, userInitiated: true))
            if controller.offersRegistrarBalance {
                rows.append(number("serverPlan.balanceAlert", String(localized: "Namecheap balance alert (USD)"), settings.serverPlanBalanceAlert, placeholder: "20",
                                   caption: String(localized: "A notification on the Mac and the phone when the balance goes under this (once, until it's topped up). 0 turns it off.")) { value in
                    model.mutate { $0.settings.serverPlanBalanceAlert = max(0, value) }
                    controller.balanceThresholdChanged()
                    return nil
                })
            }
            if controller.me?.has(feature: ServerPlanContract.Feature.containerEvents) == true {
                rows.append(setting("serverPlan.containerAlerts", String(localized: "Notify about container problems"), \.serverPlanContainerAlerts, userInitiated: true))
            }
        }
        return [SectionSpec(title: "ServerPlan",
                            footer: String(localized: "The panel address and the API token are set on the Mac (Settings › ServerPlan); the token never leaves its keychain."),
                            entries: rows)]
    }

    // MARK: Simulators

    private func simulators() -> [SectionSpec] {
        var rows: [Entry] = [
            toggle("simulators.tab", String(localized: "Show the Simulators tab (File › Simulators…)"), model.deck.settings.simulators,
                   caption: String(localized: "Lists iOS, watchOS and visionOS simulators with their memory and the sessions using them, with Boot, Shut Down, Open and Erase. Nothing is read while the tab is closed or hidden.")) { on in
                model.mutate { $0.settings.simulators = on }
                if !on { model.tabs.close(.simulators) }
                return nil
            },
        ]
        if SimulatorsController.locateSimslim() != nil {
            rows.append(setting("simulators.slim", String(localized: "Slim agents' simulators (simslim)"), \.simulatorsSlim,
                                caption: String(localized: "claudedeck sim acquire turns off the background services a simulator doesn't need, so it uses about a quarter of the memory. StoreKit and iCloud Keychain stay on; an app lists what else it needs in simslim.json. Only simulators ClaudeDeck holds are changed."),
                                userInitiated: false))
        } else {
            rows.append(note("simulators.slimMissing", String(localized: "Install simslim (brew install mobai-app/tap/simslim) and agents' simulators use about a quarter of the memory.")))
        }
        return [SectionSpec(title: String(localized: "Simulators"), entries: rows)]
    }

    // MARK: iCloud

    private func iCloud() -> [SectionSpec] {
        let settings = model.deck.settings
        var rows: [Entry] = [
            toggle("iCloud.sync", String(localized: "Sync projects and groups with iCloud Drive"), settings.iCloudSync,
                   enabled: DeckSyncController.isAvailable || settings.iCloudSync) { on in
                model.mutate { $0.settings.iCloudSync = on }
                model.sync.refresh()
                return nil
            },
        ]
        if !DeckSyncController.isAvailable {
            rows.append(note("iCloud.off", String(localized: "iCloud Drive is off on this Mac (~/Library/Mobile Documents/com~apple~CloudDocs is missing). Turn it on in System Settings › Apple Account › iCloud › iCloud Drive.")))
        } else if settings.iCloudSync {
            if let error = model.sync.lastError {
                rows.append(note("iCloud.error", error))
            } else if let at = model.sync.lastSyncAt {
                rows.append(info("iCloud.last", String(localized: "Last sync"), at.formatted(date: .omitted, time: .standard)))
            }
        }
        return [SectionSpec(title: "iCloud", entries: rows)]
    }

    // MARK: Claude Code

    private func claudeCode() -> [SectionSpec] {
        let installed = model.hooksInstalled
        let pencilFound = PencilApp.mcpBinary != nil
        return [
            SectionSpec(title: String(localized: "Claude Code Hooks"),
                        footer: String(localized: "ClaudeDeck adds only its own status hook to ~/.claude/settings.json; it leaves other hooks alone and makes a backup before every change. The hook only runs in ClaudeDeck terminals."),
                        entries: [
                info("claudeCode.hooks", String(localized: "Status"), installed ? String(localized: "Installed") : String(localized: "Not Installed")),
                action("claudeCode.reinstall", String(localized: "Reinstall")) { model.installHooks() },
                info("claudeCode.claude", "claude", model.claudePath ?? String(localized: "Not found")),
            ]),
            SectionSpec(title: "Pencil", entries: [
                setting("claudeCode.pencil", String(localized: "Connect Claude sessions to Pencil (Pen.app)"), \.pencilMCP,
                        caption: String(localized: "New and resumed Claude sessions get Pencil's MCP server (as “pencil-desktop”, via --mcp-config), connected to the Pencil desktop app instead of the VS Code extension. Your global Claude configuration is not changed. Already running sessions need a restart."),
                        enabled: pencilFound, userInitiated: true),
            ]),
        ]
    }

    // MARK: Builders

    private func toggle(_ key: String, _ title: String, _ value: Bool, caption: String? = nil, enabled: Bool = true,
                        set: @escaping (Bool) -> String?) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .toggle(value), enabled: enabled)) { value in
            guard let on = value.bool else { return Self.badValue }
            return set(on)
        }
    }

    /// A plain DeckSettings switch.
    private func setting(_ key: String, _ title: String, _ path: WritableKeyPath<DeckSettings, Bool>, caption: String? = nil,
                         enabled: Bool = true, userInitiated: Bool) -> Entry {
        toggle(key, title, model.deck.settings[keyPath: path], caption: caption, enabled: enabled) { on in
            model.mutate(userInitiated: userInitiated) { $0.settings[keyPath: path] = on }
            return nil
        }
    }

    private func stepper(_ key: String, _ title: String, value: Double, range: ClosedRange<Double>, step: Double,
                         caption: String? = nil, enabled: Bool = true, set: @escaping (Double) -> Void) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption,
                                      control: .stepper(value: value, min: range.lowerBound, max: range.upperBound, step: step), enabled: enabled)) { value in
            guard let number = value.number, number.isFinite else { return Self.badValue }
            set(min(max(number, range.lowerBound), range.upperBound))
            return nil
        }
    }

    /// Options are sent by position; the Mac maps the index back to the value.
    private func choice<T: Equatable>(_ key: String, _ title: String, current: T, options: [(T, String)], caption: String? = nil,
                                      enabled: Bool = true, set: @escaping (T) -> Void) -> Entry {
        let selected = options.firstIndex { $0.0 == current }.map(String.init) ?? ""
        let items = options.enumerated().map { RemoteSettingOption(id: String($0.offset), title: $0.element.1) }
        return Entry(item: RemoteSettingItem(id: key, title: title, caption: caption,
                                             control: .choice(selected: selected, options: items), enabled: enabled)) { value in
            guard let id = value.string, let index = Int(id), options.indices.contains(index) else { return Self.badValue }
            set(options[index].0)
            return nil
        }
    }

    private func text(_ key: String, _ title: String, _ value: String, placeholder: String?, caption: String? = nil,
                      multiline: Bool = false, set: @escaping (String) -> Void) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .text(value, placeholder: placeholder),
                                      multiline: multiline ? true : nil)) { value in
            guard let text = value.string else { return Self.badValue }
            set(text)
            return nil
        }
    }

    /// Free text whose setter can refuse it.
    private func checkedText(_ key: String, _ title: String, _ value: String, placeholder: String?, caption: String? = nil,
                             set: @escaping (String) -> String?) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .text(value, placeholder: placeholder))) { value in
            guard let text = value.string else { return Self.badValue }
            return set(text)
        }
    }

    /// A write-only secret: the phone gets an empty field (the placeholder says whether one is
    /// set) and can only replace it; an empty value is ignored (removing is a separate action).
    private func secret(_ key: String, _ title: String, isSet: Bool, placeholder: String, setPlaceholder: String? = nil,
                        caption: String? = nil, set: @escaping (String) -> Void) -> Entry {
        let hint = isSet ? (setPlaceholder ?? String(localized: "Set; type a new one to replace it")) : placeholder
        return Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .text("", placeholder: hint))) { value in
            guard let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines) else { return Self.badValue }
            guard !text.isEmpty else { return nil }
            set(text)
            return nil
        }
    }

    private func number(_ key: String, _ title: String, _ value: Double, placeholder: String?, caption: String? = nil,
                        set: @escaping (Double) -> String?) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .number(value, placeholder: placeholder))) { value in
            guard let number = value.number, number.isFinite else { return Self.badValue }
            return set(number)
        }
    }

    private func info(_ key: String, _ title: String, _ value: String, caption: String? = nil) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .info(value)), apply: nil)
    }

    private func note(_ key: String, _ text: String) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: text, control: .note), apply: nil)
    }

    private func action(_ key: String, _ title: String, caption: String? = nil, destructive: Bool = false, confirm: String? = nil,
                        enabled: Bool = true, run: @escaping () -> Void) -> Entry {
        Entry(item: RemoteSettingItem(id: key, title: title, caption: caption, control: .action(destructive: destructive, confirm: confirm), enabled: enabled)) { value in
            guard value == .action else { return Self.badValue }
            run()
            return nil
        }
    }

    /// Remove Account, as `claudedeck account remove`: idle sessions on it move to the default
    /// account first; while one is working or waiting, the phone is told which and nothing changes.
    private func removeAccount(_ account: ClaudeAccount) -> Entry {
        let label = model.accountLabel(account.id)
        let item = RemoteSettingItem(id: "accounts.remove.\(account.id)", title: String(localized: "Remove \(label)"),
                                     caption: String(localized: "Its sessions move to the default account. The login stays in the Mac's Keychain."),
                                     control: .action(destructive: true, confirm: String(localized: "Remove \(label)")))
        return Entry(item: item) { [model] value in
            guard value == .action else { return Self.badValue }
            let busy = model.busySessionNames(on: account, caller: nil)
            guard busy.isEmpty else {
                return String(localized: "Still working on this account: \(busy.joined(separator: ", ")). Try again when they're idle.")
            }
            Task { _ = await model.removeAccountMovingIdleSessions(account, caller: nil) }
            return nil
        }
    }

    private static var badValue: String { String(localized: "That value doesn't fit this setting.") }

    // MARK: Category names

    static func title(_ category: SettingsCategory) -> String {
        switch category {
        case .general: String(localized: "General")
        case .sidebar: String(localized: "Sidebar")
        case .sessions: String(localized: "Sessions")
        case .accounts: String(localized: "Accounts")
        case .terminals: String(localized: "Terminals & Editor")
        case .notifications: String(localized: "Notifications")
        case .agents: String(localized: "Agents")
        case .codingAgents: String(localized: "Coding Agents")
        case .resources: String(localized: "Resources")
        case .remote: String(localized: "Remote")
        case .duet: String(localized: "Duet")
        case .serverPlan: "ServerPlan"
        case .simulators: String(localized: "Simulators")
        case .iCloud: "iCloud"
        case .claudeCode: "Claude Code"
        }
    }

    static func tint(_ category: SettingsCategory) -> String {
        switch category {
        case .general, .terminals: "gray"
        case .sidebar, .iCloud: "blue"
        case .sessions: "green"
        case .accounts: "orange"
        case .notifications: "red"
        case .agents: "purple"
        case .codingAgents, .serverPlan: "indigo"
        case .resources: "pink"
        case .remote: "teal"
        case .duet: "mint"
        case .simulators: "cyan"
        case .claudeCode: "brown"
        }
    }
}

/// What the phone's agent rows need that can't be read at once: the xAI model list (fetched
/// once, in the background) and the last Test answer per agent. The phone sees them the next
/// time it loads the settings.
@MainActor
enum RemoteAgentEdits {
    static private(set) var models: [String] = []
    static private(set) var modelsError: String?
    static private var loadingModels = false
    static private(set) var tests: [UUID: String] = [:]
    static private(set) var testing: Set<UUID> = []

    static func loadModelsIfNeeded() {
        guard models.isEmpty, !loadingModels, AgentKeychain.xaiKey?.isEmpty == false else { return }
        loadingModels = true
        Task { @MainActor in
            do {
                models = try await AgentRunner.xaiModels()
                modelsError = nil
            } catch {
                modelsError = error.localizedDescription
            }
            loadingModels = false
        }
    }

    static func test(_ id: UUID, model: AppModel) {
        guard let profile = model.agents.first(where: { $0.id == id }), !testing.contains(id) else { return }
        testing.insert(id)
        tests[id] = nil
        Task { @MainActor in
            let answer: String
            do { answer = try await AgentRunner.test(profile) } catch { answer = error.localizedDescription }
            tests[id] = String(answer.prefix(600))
            testing.remove(id)
        }
    }
}
