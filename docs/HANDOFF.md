# HANDOFF

2026-12-12: Fix for the account-move confirmation dialog (task from AppFactory 8A53DB87).

## Done
- Fixed in local commits c9a0da2 and eb52ea0 on main. They are not pushed yet.
  - ClaudeDeck now also answers Claude Code's "Copy this session to …?" confirmation with Continue. In that dialog Go Back is preselected.
  - With no pointer visible, it assumes the pointer is on Go Back.
  - The dialog watch keeps going after the first answer.
  - Callers wait 5 s after an answer before typing anything.
  - Files changed: `Sources/ClaudeDeckCore/ClaudeAccountDialog.swift`, `Sources/ClaudeDeck/AppModel+AccountDialog.swift`, `AppModel.swift` (`accountDialogAnswered` is now `(kind, at)`).
  - New tests in `ClaudeAccountDialogTests`; they pass.
- Tagio D300B0A4: unstuck by hand (Up + Return) and now at an empty prompt. AppFactory must resend its message.
- ServerPlan 2E9011B4: still stopped. This session gets `not_yours` when it tries to resume it, so AppFactory has to resume it.
- Report sent to AppFactory.

## Next
- The auto-mode classifier denied the version bump to 0.6.78 together with the push. Wait for the owner's approval.
- After approval:
  1. Bump `Config/Shared.xcconfig` to 0.6.78 / 115.
  2. Commit and push.
  3. Run `echo y | ./release.sh --draft`, then `./publish.sh`. Both must run unsandboxed.
  4. Run `./ios-release.sh`.

## Gotchas
- The full `swift test` run fails some Remote*/Loopback suites only under parallel load. Run alone, they pass 48/48. This is unrelated to the fix.
- 0.6.78 (build 115) was released from tag v0.6.78 (494e29c), but the build may have started before 5f5c401 was merged (not verifiable from the binary).

## claudeDeck lead session (CC6FD2EB), 2026-12-12
- Released 0.6.79 (116): Mac (appcast 0b24349) + iOS uploaded to TestFlight. Contains the inbox badge fix (`InboxSeenGate`) + inbox list filter, and the account-dialog fix. 0.6.78 was published by the other session without the inbox fix; 0.6.79 supersedes it. Owner told (inbox m_3ed63c9921).
- Duet follow-up: owner asked whether ClaudeDeck can be a Duet connector. Answered (inbox m_451cf801dd, m_05f3603556): likely yes via a claude.ai custom connector (remote MCP; Duet's custom-connector support is unconfirmed by Anthropic). Duet can't talk to a Remote Control session directly. Recommended design: MCP connector as the door + an always-on "Duet agent" session behind it (tools: inbox, decisions, send-to-agent; approvals still go to Kararlar). Needs public HTTPS + OAuth relay. Estimate 2-3 days. Waiting on owner: is "Add custom connector" visible in claude.ai Settings › Connectors? Don't build before he answers.
- Older: owner asked how to integrate Claude Duet. Answered (inbox m_77cc771f6d): Duet has no inbound API; quick path = mirror Owner Inbox posts/decisions to Slack or Gmail so Duet surfaces them (~0.5 day); full path = remote MCP connector for ClaudeDeck (2-3 days, needs Duet custom-connector support, unverified). Waiting for owner: Slack or Gmail? Don't build before he answers.
- Gotcha: demo E2E trick: macOS hides other processes' env, so wrap the demo's bin/claude to dump env (CLI token) and use `script -q` for a tty log; count markers with `grep -a`.
- Gotcha: two sessions release from this checkout; check `pgrep -fl release.sh` and the appcast before bumping.
- Released 0.6.80 (117), Mac live + iOS uploaded: AppFactory/Veilnum bug fixed (a `claudedeck new` session stayed stopped when the npm claude CLI updated in the same minute: shell exit 127, no transcript, `resume` refused). `MissingClaudeRetry` retries a start that exits 126/127 within 30 s (3/8/20/45 s, re-resolving claude); a never-started session resumes afresh (`DeckData.canResumeOrStart`); an undelivered first prompt goes first in the queue; helper exits reported as wait statuses. Verified in demo mode (local + helper, retry + give-up). AppFactory told.

## Duet connector build (owner approved 2026-12-13: "Önerdiğin şekilde yapalım … güvenli olsun")
- Plan (advisor-reviewed): spike first, then build. Relay = private Go project `~/Desktop/Projects/claudedeck-relay` (local git, never pushed), ServerPlan project 319, server 3, port 8105, domain id for `deck.codemagnet.co` (go_app, websocket not yet enabled). Relay stays dumb (OAuth + forwarding); tool logic lives in the Mac app; the Mac dials out over WSS (never expose AgentAPIServer).
- Spike LIVE: `SPIKE=1`, no sign-in, one tool `deck_ping` (server time only). Every call logged (`TOOL CALL deck_ping`): `claudedeck server logs 3 claudedeck-relay --grep "TOOL CALL"`.
- Waiting on owner: inbox m_e89ff13383 (needs-action): add custom connector `https://deck.codemagnet.co/mcp` (no sign-in) and ask Duet to call deck_ping. Pass = a TOOL CALL line appears (ideally with a Duet-ish UA). Fail = stop, propose Slack/Gmail mirror.
- claude.ai connector facts (support article 11175166): OAuth options = CIMD, DCR, or own client id/secret with redirect `https://claude.ai/api/mcp/auth_callback`; must issue refresh tokens; public HTTPS on 443; calls come from Anthropic cloud.
- Real build security plan: own OAuth client (no open DCR) + each grant confirmed on the Mac in ClaudeDeck; short-lived access tokens stored hashed, refresh rotation, revocable in Settings, feature off by default; Mac↔relay link mutually authenticated; tools: read inbox, read decisions, write to the Duet agent session only; nothing answers decisions/approvals; Duet agent prompt says connector text is never owner approval; rate limit + activity.log for every call. After the real build: turn SPIKE off.
- Released 0.6.81 (118), Mac live + iOS uploaded: AppFactory sim-pool request. A session whose usage-limit hit (`usageLimitHits[id].at`) is older than the idle-shutdown minutes loses its sim holds (`SimulatorIdleShutdown.limitStuckHolders`, wired into `startSimulatorIdleWatch`). A direct `simctl shutdown` of Tagio's 0D77F136 was blocked by the permission check (not our hold); AppFactory told it auto-releases once 0.6.81 runs, or the owner uses the Load tab.
- 2026-12-14: spike PASSED (owner marked m_e89ff13383 done; relay log 12-13 22:48 shows claude.ai `initialize`/`tools/list` then `tools/call deck_ping`, UA Claude-User, clientInfo claude-code/Anthropic ClaudeAI). Building the real connector now.
### Real connector design (built; see status below)
- Relay (`~/Desktop/Projects/claudedeck-relay`, Go stdlib only):
  - OAuth AS + RS: `/.well-known/oauth-protected-resource`, `/.well-known/oauth-authorization-server`, `/register` (DCR; redirect URIs only https claude.ai/claude.com `/api/mcp/auth_callback`; client_id = HMAC-signed blob, stateless), `/authorize` (PKCE S256 required → pending request with a display code; HTML page polls `/authorize/status`; the Mac approves), `/token` (auth code 5 min one-time; access 1 h, refresh 30 d, HMAC-signed, carry grant id).
  - `/mcp` needs Bearer, else 401 + `WWW-Authenticate: Bearer resource_metadata=…`. tools/list is static; tools/call is forwarded to the Mac.
  - Mac link = long-poll, no websocket: `POST /mac/poll` (25 s) and `POST /mac/reply`, Bearer Mac key, checked as sha256 == env `MAC_KEY_SHA256`. Mac not seen for 40 s → tool error "ClaudeDeck çevrimdışı".
  - Env: `BASE_URL`, `MAC_KEY_SHA256`, `TOKEN_KEY` (secret), `PORT`. Rate limits on authorize/token/tools.
- Mac (ClaudeDeck):
  - The Mac is the grant authority. Each tool call carries the grant id; the Mac refuses revoked or unknown grants. Grants live in `duet.json` (next to the deck data); the key lives in the Keychain; `duet.json` holds the key's sha256 fingerprint.
  - Authorize = an Approvals card (kind `.other`, phone may approve) with the display code.
  - Tools:
    - `gelen_kutusu`: inbox list
    - `kararlar`: pending decisions, read-only
    - `proje_durumlari`
    - `ajana_yaz`: text `[Duet] …` goes only to the Duet agent session (autoResume/enqueue). It is never owner approval.
  - Settings section: toggle, status, revoke grants, agent session.

### Duet connector status (2026-12-14, before compaction)
- Built and demo-E2E tested.
  - Relay commits 83d7c5b and the next one (local repo `~/Desktop/Projects/claudedeck-relay`; go test passes).
  - Mac commit 71cac32 is LOCAL, NOT PUSHED.
  - Files: `Sources/ClaudeDeckCore/DuetConnector.swift`, `Sources/ClaudeDeck/AppModel+Duet.swift` (DuetController; `AppModel.duet`), `Sources/ClaudeDeck/DuetSettingsView.swift` (Settings › Duet), xcstrings tr entries, `Tests/ClaudeDeckCoreTests/DuetConnectorTests.swift`.
  - Demo hook: `CLAUDEDECK_DEMO_DUET_APPROVE=1` auto-approves the card (demo only).
- E2E scripts in the scratchpad (may be gone):
  - `e2e.py`: register, authorize, token, 4 tools.
  - `e2e-call.py`: one tool call.
  - Run a local relay with `PORT=18105 BASE_URL=http://127.0.0.1:18105 TOKEN_KEY=… MAC_KEY_SHA256=<demo duet.json keyFingerprint>`.
  - Demo `duet.json` = `{"enabled":true,"relayURL":"http://127.0.0.1:18105","agentSessionID":…}`. Launch with KEEP=1 after the first run.
- Verified: approve → token → tools OK; Mac offline → "ClaudeDeck çevrimdışı"; revoked grant → refused; empty lists → "Kayıt yok."
- Owner told: features m_4ff249ea9e, security m_64efa93078. Promised there: the pairing window and Mac-only approval.
- Done 2026-12-14 (items 1-6 of the old TODO): pairing window (Settings › Duet › Add Connection, 15 min, one connection, other cards withdrawn), card not approvable from phone or notification, `approvalCallFinished` after the outcome, stale cards are cancelled by `loadApprovals` on relaunch (replay-less), `byOwner: false` (a stopped agent closed by itself is resumed; demo-verified), relay loosened + refusal logs (relay 1a01f77, NOT deployed), Duet agent project ABD92D19 / session 82B4450C ("Duet Ajanı", ~/Desktop/Projects/DuetAgent/CLAUDE.md).
  - Demo E2E verified: no window → denied at once; window open (hook `CLAUDEDECK_DEMO_DUET_PAIRING=1`) → approved, tools OK; second sign-in after it → denied.
  - NOT verified visually: the Add Connection button/countdown and the Turkish card (computer use was held by another session).
  - Known gap: refresh-token reuse is refused with no grace; a lost refresh response means reconnecting in claude.ai.
- Remaining:
  7. 0.6.82 released; owner updated. Relay deployed (#1418, commit 1a01f77, real TOKEN_KEY secret + MAC_KEY_SHA256 + BASE_URL, SPIKE=0 is ignored by the full build); /health mac:true. Owner steps posted m_43f2c922b7 (needs-action). Watcher: relay `scripts/check-signin.sh` under watch-loop. Next: on CHANGED read the refusal reason, fix, redeploy; on approve, check a tool call works and close m_43f2c922b7.
  8. Deploy order:
     - Write the real `~/Library/Application Support/ClaudeDeck/duet.json` `{"enabled":true,"agentSessionID":<Duet agent id>}`. The data dir is where deck.json is; verify the path. 0.6.81 ignores it.
     - Owner updates to 0.6.82. The app makes the key and the fingerprint.
     - Watch for `keyFingerprint` in it, then set ServerPlan env (project 319):
       - `TOKEN_KEY` = `openssl rand -hex 32`, set as a secret via stdin, never echoed;
       - `MAC_KEY_SHA256` = the fingerprint;
       - `BASE_URL`;
       - remove `SPIKE`.
     - Deploy and check `/health` for `mac:true`.
     - Owner: delete "ClaudeDeck test", add `https://deck.codemagnet.co/mcp` (OAuth), press "Bağlantı ekle" in Settings › Duet first, approve the card on the Mac.
- 0.6.81 follow-up (low): the limit-stuck release ignores `inUse`. The limit hit is cleared when the session works again (AppModel+UsageLimit.swift:152), so the risk is low.

## Screen sharing upstream (2026-12-14)
- Owner: VNC keeps freezing/blanking. Upstream (nekohasekai/open-screen-sharing) has 51 commits after our base 7c4db1a0 (inbox m_8510e3d528).
- Quick fix shipped first: fork branch `claudedeck-vnc-fixes` (7df426d) = our db31aa8 + cherry-picks 50325d5, 2826cd6, 9c7a7d6 (HP video freeze after resolution change), e11ca1a. Submodule moved there; ClaudeDeckRemote 0.6.83 (120) via ios-release.sh.
- Full merge still open (assistive-ball toolbar, portrait trackpad, Duo, sing-ffi build): trial merge has 8 conflicted files (multiple addresses overlap ours). Scratch clone at scratchpad/oss. Waiting for the owner's go.
- Owner screenshot (iPad, 21:28): "The Mac isn't taking keys" warning on session D9736B28 "/" (process alive, no dropped-input notice on the Mac), and the terminal accessory key row overlapping the sidebar text. Not investigated yet.
- 2026-12-14 later: fork agent could NOT reproduce "Mac isn't taking keys" in the simulator harness (demo host, ptyd sessions, host relaunch all echo; inputDropped 0). Owner then said: starting a terminal from the phone starts Claude. Cause found: New Session sheet read `newSessionKind` from a separate @State only inside `.sheet` → opened as Claude. Fixed in b4ddda0 (sheet(item:) carrying kind). Unverified on device. The "keys" warning was likely a Claude session the owner thought was a shell, plus maybe stalled output; recheck after 0.6.84.
- Conversation tab works (agent verified). Gap: a send refused while the session waits on a permission prompt shows no reason (RemoteStore.swift:1142).
- Owner: after background, with in-app Tailscale the PC/screen doesn't connect; with the system Tailscale VPN it does. Cause: the screen-sharing Go library dials OS sockets (TCP + UDP for High Performance, internal/rfb/media/socket.go:38); in-app tsnet is userspace, so 100.x is unreachable without the system VPN. Options: clear message in the Screen tab when only in-app Tailscale is up (cheap), or a loopback TCP forwarder via tailscale_dial (standard VNC only, no HP). Not built.
- Still open: accessory key row overlapping the sidebar on iPad (screenshot), full upstream merge (assistive ball etc.).

## 2026-12-15 (claudeDeck lead)
- iPad launch hang (0x8BADF00D scene-create watchdog, owner .ips 2026-12-14 21:56, iPad19,2 iOS 27.2): a restored terminal built `.keyboard` UIInputViews inside a SwiftUI update, which created the keyboard window and re-entered the update. Fix 1b9565d: lazy `installKeyboard` (built in `becomeFirstResponder`) + `KeyboardWindowGate` (keyboard window warmed one main-queue turn before the terminal). ClaudeDeckRemote 0.6.85 (122) uploaded. Not reproduced in a simulator; waiting for the owner to confirm the app opens (send new .ips if not). 0.6.84 (121) = New Terminal fix.
- Duet: connected 2026-12-14 21:44 UTC (sign-in X4N-8X4 approved on the Mac, grant g_26a643f7; 36U-B39 withdrawn). First tool use not yet seen: watcher on activity.log Duet lines (scratchpad duet-use.sh). When it fires: close m_43f2c922b7, set project status.
- AppFactory request (owner feedback): deep links. 5f2c37b, 0.6.86 (123): `claudedeck://inbox/m_…`, `claudedeck://decision/d_…`, `claudedeck://wait/w_…` (`OwnerLink`, Core). Bare ids are links in Mac inbox/decision/Portfolio markdown and on the phone; ⌘-click in terminals (SwiftTerm's own detection ignores custom schemes, so `TerminalRegistry.mouseUp` handles it); inbox search matches ids. Documented in docs/agents.md › Owner Inbox. AppFactory told the format. UI clicks not verified by hand.
- Owner m_87fbd88ffb: the inbox composer's "To" follows the current project on This Project ⇄ All Projects and on project changes under This Project (`inboxScopeChanged`); default under This Project = the project's Claude session even when a terminal is selected. In 0.6.86.
- Release 0.6.86 (Mac draft+publish+iOS upload) started in the background; check its result, then post a short inbox note for m_87fbd88ffb.
- 0.6.86 released (Mac appcast dba54e1, iOS uploaded). Owner told m_a940ab92e1.
- NEW TASK (owner, 2026-12-15): Antigravity CLI (`agy`) sessions, sub-agents both ways, its limits. Plan: docs/antigravity-plan.md. Waiting: owner signs in to agy (inbox note). Start with step 1 (session kind) now.
- Duet first tool use: watcher stopped for compaction; check later: grep -i duet ~/Library/Application\ Support/ClaudeDeck/activity.log | tail
- 2026-12-15 later (uncommitted until noted): Antigravity step 1+2 built.
  - `TerminalAgent` (Core, TerminalAgent.swift): agy session = `.shell` + `DeckSession.agent`, Program Status forced, `AGY_CLI_OSC7501=on`, shell types `agy …`; first prompt via file; restart `--continue` unless another agy terminal runs in the folder. Menus: File › New Antigravity Session, project menu. `claudedeck new --agent antigravity`, `claudedeck agy run|usage|models` (script-only, default --mode auto). `wait` = `SessionCLI.agentProgress`. Agent terminals get full CLI scopes (can start Claude).
  - Owner signed in (m_3fda58758f done; Google AI Ultra). Real agy verified headless: text, image analysis, image generation (needs --mode auto), audio transcription, video analysis. Video generation untested.
  - Skill ~/.claude/skills/antigravity-subagent, pointer in ~/.claude/CLAUDE.md, ~/.gemini/GEMINI.md (claudedeck usage for agy).
  - Owner asks (same day): sidebar search (built: `SidebarSearch` Core + field above the list, ⌥⌘F, Return opens first) and "Waiting for You" as a badge row with a popover (built).
  - Next: demo check (tools/demo.sh has CLAUDEDECK_AGY_PATH stand-in tools/demo-agy.sh), commit, step 3 usage view (`agy usage --json` shape in docs/antigravity-plan.md), phone (agent kind on the wire + New Antigravity), release 0.6.87.
- Duet: first real tool calls 2026-12-14 22:24 UTC (kararlar, proje_durumlari, gelen_kutusu). Duet item closed.
- Committed a003dc5 + 390e2fd (0.6.87, 124). Demo E2E verified via the demo's CLI: `new --agent antigravity --prompt` → list kind antigravity, running → wait finished, prompt file removed; `send --enter` → running → finished. Sidebar search / waiting popover / usage footer NOT checked on screen (demo and real app share a bundle id; don't drive it with computer use).
- 0.6.87 Mac release started (release.sh --draft && publish.sh, log scratchpad/release-087.log). iOS unchanged, not uploaded.
- Next: inbox note to owner (Antigravity done + how; search; waiting popover), project status; then phone: agent kind on the wire + New Antigravity Session on the phone, Antigravity usage on the phone; `account list` Antigravity line.
- 0.6.87 LIVE (appcast 808943b). Owner told m_bd42e8eb33; project status "0.6.87 yayında".
- NEXT (owner request, Antigravity phone side): RemoteSession wire: keep kind "terminal" for old phones, add optional `agent` field → phone icon; phone New Session sheet gets "Antigravity" (host Feature flag + host handler calling `newAgentSession`); Antigravity usage on the phone; `claudedeck account list` Antigravity line. Then iOS release.
- Gotchas: demo E2E via the demo's CLI only (wrap demo bin/claude to dump CLAUDEDECK_CLI_* env; set settings.sessionsMayStartSessions in demo deck.json); `send` to agy needs `--enter`; headless agy needs `--mode auto` for tools (image generation).
- 2026-12-15 phone side built (commits after 2b09c3c): wire `RemoteSnapshot.terminalAgents` (+quota), `RemoteSession.terminalAgent`, `startAgent`, `Feature.terminalAgents`; phone: New Antigravity Session (header +, project menu, sheet segment), atom icon, `AgentQuotaRow`; `account list` text line. Tests 1321 pass, iOS compiles (needs -skipPackagePluginValidation -skipMacroValidation). E2E (demo host + sim phone) running in a fork. Then: bump 0.6.88, Mac release + ios-release.sh (both needed: phone gates on the host feature), inbox note for the Antigravity request.
- 0.6.88 LIVE (Mac appcast 2bebb79; iOS 0.6.88 uploaded). E2E passed (fork, demo host + sim phone): quota on phone, start from phone with prompt, resume with --continue (fix 0f28c9b, also Mac Reopen), account list line. DebugHooks `agy.txt` hook added. Owner told via inbox. Antigravity request DONE.
- Leftover cosmetic: the agy launch line shows `^[[200~…^[[201~` (command typed before the shell is ready; same as startupCommand). Optional: capture agy conversation id; video generation untested.
- 0.6.89: agy terminals default --mode auto + per-run trusted folder via --settings (owner: permission prompt every time). AppFactory briefed on Antigravity uses.
- 0.6.89 LIVE (Mac only; iOS unchanged at 0.6.88). Owner told m_02eeca262c; status "0.6.89 yayında". AppFactory briefed (agy uses, DesignGate still required).
- 2026-12-18: iOS 0.6.90 uploaded to TestFlight. Fix: claudedeck:// links and bare m_/d_/w_ ids in the phone conversation text were plain text (TextLinks.linkify only linked http/https); now linked and opened in-app via MarkdownView openURL → store.open. Not tapped on a device yet.
- 2026-12-17: owner asked about mPad (getmacpad.com) ideas; proposed (inbox m_631e76b5a0): 1) per-window ScreenCaptureKit+H.264 streaming over our own connection instead of VNC (big, 1-2 wk), 2) iPad ⌘1-9 / ⌃Tab session switching, 3) edit bar (Undo/Select All/arrows), 4) App Intents (Siri/Shortcuts). Waiting for owner's pick; nothing started.
- 2026-12-18: Released 0.6.91 (128), Mac live + iOS uploaded. AppFactory reported PosterBoard crash dialogs. Cause: iOS 27.2 sims that keep simslim `widgets` (only they run PosterBoard) had StandBy poster configurations missing `com.apple.posterkit.provider.descriptor.identifier`, which trips an assertion in PRPosterDescriptor. Not caused by the disabled daemons. Removed the broken configurations on 2415FCD8, ABC135BE and D89E4BBA; no crash since. `sim acquire` now runs `SimPosterRepair` before boot. AppFactory told.
- 2026-12-18: Released 0.6.92 (129), Mac live + iOS uploaded. On iPad the status bar overlapped the Mac's menu bar during screen sharing: the vendored SessionView's `.statusBarHidden` doesn't reach the scene from inside the split view or tab view, so RootView now hides the status bar and system overlays while a session is on screen (`screenFillsWindow`). Not yet tested on a device.
- 2026-12-18: 0.6.93 (130): Settings › Coding Agents turns Antigravity and Codex on/off (menus, phone, `claudedeck new --agent`, `agy|codex run` via `agent-off-<agent>` markers next to the script, quota pollers). Codex (ChatGPT account) is a terminal agent: status from its title (spinner = working, "Action Required" = blocked), quota via `codex app-server`, Sign In opens a `codex login` terminal. docs/codex-plan.md. Checked against real codex 0.162 (flags, trust, update prompt, resume, exec, approval title); UI not seen on screen (demo shares the bundle id).
- 0.6.93 released 2026-12-18: Mac live, iOS uploaded to TestFlight. AppFactory told; antigravity-subagent skill has a Codex section; inbox m_2e7223fb60 (needs-action) asks the owner which device has the inbox selection problem. Gotchas: never `swift run` (launches a real ClaudeDeck); full `swift test` has timing-flaky Remote/ClaudeTrust tests under parallel load, so use `--no-parallel` (all 1340 pass); iOS sim build needs `-skipPackagePluginValidation -skipMacroValidation`; codex 0.162 has no `-a untrusted`; codex TUI starts a shared app-server daemon (normal, leave it).
- State: next = port upstream open-screen-sharing iOS toolbar UI to 0.6.94 (owner asked 2026-12-18): our SessionToolbar.swift = upstream c8b9208 (2026-10-20), ToolbarLayout.swift ≈ 70255a2; missing efbf3ca assistive ball action menu (11-24), a396281 stash to edge, 5f0f2b2, bc2b244 Duo, c2753d0 portrait trackpad. Swift UI only; not the sing-ffi Go core migration (0cac95a). Also open: owner says inbox text can't be selected/copied — textSelection is on in code; suspect the row's contextMenu (iOS long press) overrides it; asked which device.
- 0.6.90 (2026-12-16): agy terminals show 'Your turn' (not 'Terminal' + the launch command) when agy stops reporting; `programIdleSince` in TerminalRegistry, `agentStatus(of:)` in AppModel, debounced (3 s) turn-ended notice. Not yet seen on the owner's real agy session; if agy reports 'idle' only between steps, watch for flapping.
- Optional later: agy launch line shows `^[[200~…^[[201~` (typed before shell ready); capture agy conversation id; video generation untested.
- Older open items unchanged: owner to confirm iPad 0.6.85+ opens; iPad accessory key row overlap; send refused silently during permission prompt (RemoteStore.swift:1142); upstream screen-sharing merge / Tailscale-only warning undecided.
- Gotcha: agy `--settings '{"trustedWorkspaces":[cwd]}'` is session-only (verified the settings file unchanged); test agy interactively via scratchpad ptyrun.py (python pty), not stdin=/dev/null.
- 0.6.94 in progress (2026-12-18):
  - Agent reply: owner approved ("Evet yap", answer m_605f37080d). `claudedeck send parent` names the session that started or opened the caller; an agent terminal's send to its starter is typed in, prefixed `[name]` (`SessionCLI.delivery(callerAgentOf:)`). Tests `AgentReplyTests`. The skill is updated. Codex sandbox modes probably have no network to reach the API (not verified).
  - Screen sharing: submodule branch `claudedeck-0694` (based on claudedeck-vnc-fixes 7df426d, which the superproject pins) has cherry-picks 70255a2 (iPad tab bar), efbf3ca (assistive ball), a396281 (stash to edge), 5f0f2b2. Deferred: bc2b244 (Duo, 6 conflicts), c2753d0, desktop-only 5137abb/3271db3. Strings merged with a stage-diff script (only the keys each commit adds).
  - Verified 2026-12-18 on a sim (iPhone 17 Pro, landscape) against a local no-auth VNC stub (`scratchpad/bin/stubvnc.py`, phone-aspect 1311x603 so the toolbar floats instead of docking): the idle ball stashes to the right edge; tap = unstash, second tap = bar (ball, close, mouse, keyboard, …); … opens View/Control/Clipboard/Debug/Customize/Edit Connection/Settings. The fork branch claudedeck-0694 is pushed.
- Released 0.6.94 (131) 2026-12-18: Mac live (appcast f5aba1f), iOS uploaded. Tests 1342 pass (--no-parallel). Gotcha: the notarytool keychain profile flickered mid-run (found at start, missing at submit); a rerun used the API-key fallback. Next (optional): Duo bc2b244 + portrait trackpad c2753d0 into the fork; inbox selection still waits on the owner's device answer.

- Released 0.6.95 (132) 2026-12-18, Mac live + iOS uploaded. Owner: showing Antigravity/Codex limits for accounts he never added or uses is pointless. Their quota (sidebar footer, phone, `account list`) now shows only when the account is in use: some quota used (`AntigravityUsage.isInUse` / `CodexUsage.isInUse`) or a session of that agent in the deck (`AppModel.shownAntigravityUsage` / `shownCodexUsage`).
- State 2026-12-18 (after 0.6.95): nothing in progress. Waiting on the owner: which device has the inbox text-selection problem (m_2e7223fb60 closed by his reply, which didn't answer it; ask again only if he raises it). Optional next: fork cherry-picks bc2b244 (Duo, 6 conflicts in AppSettings/SessionController/PointerLoupe/ScreenWindowTracker) and c2753d0 (portrait trackpad) on branch claudedeck-0694. Gotchas: screen-sharing sim check = pair with a dummy claudedeck://pair link (127.0.0.1), run `scratchpad/bin/stubvnc.py` (no-auth RFB, phone-aspect size so the toolbar floats), write `tmp/debug/screen.txt` = vnc://127.0.0.1:5959, tap Connect via axe; the embedded `-Demo` needs `-DemoFrames` PNGs per mode, so the stub is easier. The xcstrings conflict resolver (`scratchpad/bin/merge-xcstrings.py`) adds only the keys the picked commit added (stage 3 minus stage 1). The notarytool keychain profile can vanish mid-run; a rerun falls back to the ASC API key.

- Released 0.6.96 (133) 2026-12-19, Mac live + iOS uploaded. ServerPlan asked (owner decision d_6cd4e9160d) for owner-gated decommission deletes: `server project rm PROJECT`, `domain rm DOMAIN`, `pg drop SERVER DB`, `image rm SERVER NAME:TAG` (ServerPlanCLIDecom.swift; agent API 1.7, `/me` feature `decom_delete`, featureOnly, gate `.owner`; `gated` now takes `query` for image rm's `?image=`). Tests 1344 pass (--no-parallel). ServerPlan (2E9011B4) told.
- Next (2026-12-21): nothing open. Waiting on owner: (1) check sidebar search after updating to 0.6.99, (2) the old UseUNC crash-dialog question. Gotchas: answers to asks made before the app restarted on a new version stay as notes (no claudeAsked flag); the running app must be >=0.6.97 for auto-delivery.
- State 2026-12-21 (0.6.99): Mac live. session.prompt_done (docs/agents.md), header line on agent prompts, claude-ask answers reach sessions that closed after asking (tombstone resume), sidebar search hides the list while searching (owner reported results buried; not visually verified, ask owner). iOS 0.6.99 uploaded to TestFlight. 0.6.98 iOS was never uploaded (skipped). Loopback tests fail only inside the sandbox; run them unsandboxed.
- State 2026-12-21 (later): 0.6.97 (claudedeck-ask answers go back to the asking session) and 0.6.98 (agent descriptions kept after approval, editable, in `claudedeck-ask --list` details) are live on Mac. iOS 0.6.98 upload hit ASC 429 twice (codemagnet key rate limit); a background retry loop runs every 20 min (3 tries). If it's still not uploaded, rerun `./ios-release.sh` unsandboxed with PATH=/usr/bin:/bin:/usr/sbin:/sbin. Owner: 'kod checker' is a Grok bot on his Grok Bot plan quota (webhook, no xAI API bill); this is noted in the global CLAUDE.md.
- State 2026-12-21: owner reported "SpringBoard quit unexpectedly" dialogs. Diagnosed: all crashes are inside ClaudeDeck pool simulators (SpringBoard on iPhone Duo · 1 2415FCD8 on 12-19 20:22 x5, classic-mode FBSDisplayMode assert in iOS 27.2 runtime + vm alloc failure; iPhone 17 Pro · 1 D89E4BBA x2; PosterBoard/intelligencetasksd/siriactionsd too). Apple simulator bug, not ClaudeDeck code; all pool sims are shut down. Asked owner (Turkish) whether to run `defaults write com.apple.CrashReporter UseUNC 1` (crash dialogs -> notifications); do it only after his yes.
- State 2026-12-19 (after 0.6.96): nothing in progress. Still waiting on the owner: which device has the inbox text-selection problem. Optional: fork cherry-picks bc2b244 / c2753d0.
- 2026-12-21 (owner: "Telefonda da projeler arası arama ve filtre olmalı"): commit 3d71818 (local, not pushed) adds to the phone session list a search field (`.searchable`, SidebarSearch shared from Core, added to the iOS target in project.yml) and the All / Waiting / Working filter (`SessionListFilter`, AppStorage `list.filter`) in iOS/ClaudeDeckRemote/SessionListSearch.swift; DebugHooks search.txt / filter.txt. iOS builds. E2E passed (fork; fix 6b657f5: search field placement .navigationBarDrawer(.always), else invisible). 0.6.100 (137) LIVE on Mac, iOS uploaded to TestFlight. Not checked: Resume on closed sessions in search results (demo host sends none). Owner told m_9fdcb93517. Next: nothing open.
- 2026-12-21 (owner: filter inactive projects on the phone by review/release status): d9207a7 adds stage pills to the phone's Inactive section (`InactiveStageBar`, `StagePill` shared with PortfolioScreen, AppStorage `list.inactiveStage`): All / each Portfolio stage present / Other (no app). E2E PASS (fork, demo + pool sim, Turkish). 0.6.101 (138) LIVE on Mac, iOS uploaded. Debug-only nit seen: tmp/debug/remote.txt `projectPaths` prints a code fragment. Next: nothing open.
