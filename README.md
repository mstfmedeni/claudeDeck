# ClaudeDeck

**English** · [Türkçe](README.tr.md) · [Website](https://mstfmedeni.github.io/claudeDeck/)

**A native macOS app for running Claude Code sessions across many projects from one window.**

See at a glance which session is working, which one needs permission, which one is asking a question
and which one is done and waiting for you. Allow a permission prompt right from the notification,
put sessions side by side, and pick up exactly where you left off after a restart.

ClaudeDeck doesn't wrap, imitate or screen-scrape Claude. Every session runs **your own installed
`claude` CLI** through your login shell, in an embedded terminal (SwiftTerm, a real pty). Your settings,
`CLAUDE.md` files, remote control, MCP servers, skills and other hooks keep working exactly as before.

## Screenshots

![ClaudeDeck with the sidebar, two sessions side by side and the Files panel](docs/screenshots/main.png)

**One window for every session.** Here's what the screenshot shows:
- **Sidebar (left):** every project and session, grouped. Anything that needs you shows up in the
  **Waiting for you** tray at the bottom (⌘J jumps to it). `PR #42` and `#118` are linked GitHub pull requests and issues,
  colored by their state.
- **Two panes (middle):**
  - On the left, a session waiting for permission to run a Bash command. You can answer with
    **Allow / Deny** in the pane header, or in the terminal as usual.
  - Next to it, a second session in the same project, still running.
- **Right panel:** switches between **Files** (the selected project's live file tree), **Changes**
  (source control) and **Agents** (the selected session's subagents: tree, timeline and live log).

<table>
  <tr>
    <td width="40%" valign="top">
      <img src="docs/screenshots/needs-attention.png" alt="Waiting for you: a permission prompt with Allow and Deny, a question, and a finished session">
    </td>
    <td valign="top">
      <b>Waiting for you.</b> Sessions that are waiting on you, most urgent first, in a tray at the bottom of the sidebar:
      <ul>
        <li>🔴 <b>Needs permission</b>, with the exact command and one-click Allow / Deny.</li>
        <li>🔴 <b>Asking a question</b>, with the question itself.</li>
        <li>🟡 <b>Your turn</b>: Claude finished, with its last message, until you've looked at it.</li>
      </ul>
      The same prompts arrive as macOS notifications with Allow / Deny buttons, on the Dock badge and in the menu bar.
    </td>
  </tr>
  <tr>
    <td width="40%" valign="top">
      <img src="docs/screenshots/sidebar.png" alt="Sidebar with pinned projects, colored groups, active and inactive sections">
    </td>
    <td valign="top">
      <b>Projects, groups and every state at a glance.</b>
      <ul>
        <li><b>Pinned</b> projects stay on top.</li>
        <li><b>Active</b> lists what's running, in the order you started it, with colored groups (<i>Open Source</i>, <i>Client Work</i>) and live counters.</li>
        <li><b>Inactive</b> folds away projects with nothing running.</li>
        <li>Each row shows the state, what Claude is doing right now and how long ago it changed.</li>
        <li>The branch icon marks a worktree session (<code>fix-tables</code>).</li>
        <li><b>Terminal</b> with <b>⚡ Auto</b> is a plain shell whose startup command (<code>./dev.sh</code>) runs when the app opens.</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="40%" valign="top">
      <img src="docs/screenshots/files.png" alt="Files panel with git status marks">
    </td>
    <td valign="top">
      <b>Files panel (⌘⇧E).</b> The project's file tree, updated live, with git marks:
      <ul>
        <li>Orange <b>M</b>: modified. Green <b>A/?</b>: new. Folders with changes get a dot. Files your <code>.gitignore</code> ignores stay hidden.</li>
        <li>Select a file to see its commit history and diffs, including uncommitted changes.</li>
        <li>Drag a file into a Claude pane to add it as <code>@path</code>. Drag files onto a folder to move them, or drop them in from Finder.</li>
        <li><b>Files | Changes</b> at the top of the panel switches it to source control (see the main screenshot).</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="40%" valign="top">
      <img src="docs/screenshots/widget.png" alt="Desktop widget with waiting, running and your-turn counts and the sessions that need attention">
    </td>
    <td valign="top">
      <b>Desktop widget.</b> Counts of sessions waiting, running and done, plus the first sessions that need you with what they're asking. Click a session to jump straight to it. Add it from the desktop: right-click › Edit Widgets… › ClaudeDeck.
    </td>
  </tr>
</table>

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/screenshots/tabs-editor.png" alt="Editor tabs in the toolbar with a TypeScript file open and the Files panel">
    </td>
    <td valign="top">
      <b>Tabs and the built-in editor.</b> Files open as tabs in the toolbar, next to <b>Sessions</b>, which is always the first tab (it shows the focused session's name):
      <ul>
        <li>A light code editor with syntax colors, line numbers, find and replace, and ⌘S.</li>
        <li><b>Add to Claude</b> (<code>@</code> in the path bar) inserts <code>@path</code> into the selected session, or <code>@path#L10-20</code> when lines are selected.</li>
        <li>Files opened from Quick Open or Changes use a preview tab (in italics) that the next one replaces. ⌘1 to ⌘9 and ⌃Tab switch tabs.</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/screenshots/changes.png" alt="Changes panel with staged and unstaged files, and a full-width diff tab with Stage Hunk buttons">
    </td>
    <td valign="top">
      <b>Changes (⌘⇧G).</b> Source control for the selected project:
      <ul>
        <li>Stage, unstage and discard per file or per hunk. Each diff opens as a full-width tab.</li>
        <li>Commit, amend, push and pull. The ✨ button asks your <code>claude</code> to write the commit message.</li>
        <li>Right-click a diff line › <b>Ask Claude about This Line…</b> sends <code>@path#L12</code> and your question to the session.</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/screenshots/automations.png" alt="Automations tab with a weekday schedule and run history">
    </td>
    <td valign="top">
      <b>Automations.</b> Saved prompts that start a Claude session on a schedule:
      <ul>
        <li>Every hour, every day, every weekday or every week, or only with <b>Run Now</b>.</li>
        <li>Run in the project folder or in a fresh git worktree each time. Templates to start from.</li>
        <li>A history of every run, with a link to its session. Permission prompts show up in the Waiting for you tray like any other session.</li>
      </ul>
      Automations run only while ClaudeDeck is running.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/screenshots/github.png" alt="Popover of a linked pull request with its state, failing check, requested changes and latest activity">
    </td>
    <td valign="top">
      <b>GitHub issues and pull requests.</b> Link one to a session and its badge shows the state:
      <ul>
        <li>The popover has the description, labels, CI checks, reviews and the latest comments.</li>
        <li><b>Send to Claude</b> types the link into the session. <b>Add Comment…</b> posts to GitHub.</li>
        <li>You get a notification when a review arrives, CI fails or the pull request is merged.</li>
      </ul>
      Uses your own <code>gh</code> CLI and its login; ClaudeDeck stores no tokens.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/screenshots/quick-open.png" alt="Quick Open sheet listing files that match cart">
    </td>
    <td valign="top">
      <b>Quick Open (⌘P) and Find in Files (⌘⇧F).</b> Jump to any file in the project by typing part of its name. ↩ opens it, ⌥↩ adds it to Claude as <code>@path</code>. Find in Files searches the contents, untracked files included.
    </td>
  </tr>
</table>

<table>
  <tr>
    <td><img src="docs/screenshots/settings-general.png" alt="General settings: theme, quit confirmation, menu bar mode"></td>
    <td><img src="docs/screenshots/settings-sessions.png" alt="Session settings: auto /compact threshold, continue message, notifications"></td>
  </tr>
  <tr>
    <td valign="top"><b>Settings › General:</b> System / Light / Dark theme, a confirmation before quitting while terminals run, and a menu-bar-only mode when the window is closed.</td>
    <td valign="top"><b>Settings › Sessions and Alerts:</b> the token threshold for automatic <code>/compact</code>, an optional "continue" message after an automatic resume, and notification options.</td>
  </tr>
</table>

<sub>Screenshots use the built-in demo mode (<code>tools/demo.sh</code>) with made-up projects, repositories and people.</sub>

## What it is, and what it isn't

| ClaudeDeck **is** | ClaudeDeck **is not** |
|---|---|
| A **session manager** that runs your installed `claude` CLI in real terminals | A chat client or API client that replaces Claude Code |
| A dashboard that learns session state from Claude Code's official **hooks** | A tool that reads the screen, parses terminal output or logs keystrokes (the optional Program Status for plain terminals only picks up the status escape sequences programs send) |
| A local macOS app that gathers many projects and parallel sessions in one window | A cloud service, an account system or telemetry. Nothing leaves your Mac unless you turn it on: remote access to your own devices (encrypted), iCloud sync, and agents you add (they get the session context you send them; see [Agents](docs/agents.md)) |
| A shell around your own settings, `CLAUDE.md` files, MCP servers and skills | A plugin that changes Claude Code's behavior, permission rules or model |
| A shortcut that sends the key *you* would press to a permission prompt | An automation that approves permissions on its own |

Billing, usage limits and sign-in stay entirely with Claude Code. ClaudeDeck doesn't touch them.

## Highlights

- 🟢🔴🟡 **Live status:** running, needs permission, asking a question, or your turn, for every session.
  The state comes from Claude Code hooks, not from reading the screen.
- 🔔 **Notifications, Dock badge, menu bar item and a desktop widget**, so you never miss a session
  that needs you.
- ✅ **Allow or Deny from the app:** from the notification, the list or the pane header.
- 🗂 **Projects and groups:** pin projects, use colored groups, and sessions that need attention float to the top.
- 🪟 **Side-by-side panes:** drag and drop up to four sessions next to each other.
- ♻️ **Persistence:** open sessions come back with `claude --resume` after a restart and carry on as
  they were. Optionally (Settings, off by default) `/compact` is sent when the context has grown too large.
- 🌿 **Worktree sessions:** run parallel sessions in the same project, each in its own
  `claude --worktree`, so they never edit the same files.
- 📁 **Files panel:** a live file tree with git status marks, per-file history and diffs, Quick Open (⌘P)
  and Find in Files (⌘⇧F). Drag a file into a terminal to add it as `@path`.
- 📑 **Tabs and a built-in editor:** files, diffs and Automations open as tabs next to your sessions. A light
  code editor with syntax colors, find and replace, and "Add to Claude" for `@path#L10-20`.
- 🔀 **Changes (⌘⇧G):** stage, unstage and discard by file or hunk, commit, push and pull, with a commit
  message written by Claude. Switch and create branches, browse a commit graph and manage worktrees.
- 🐙 **GitHub links:** attach an issue or pull request to a session and see its state, reviews and CI;
  get notified when they change. **Fix with Claude** sends a failed CI job's log to the session. Uses your `gh` CLI.
- 📥 **GitHub Inbox:** the open issues and pull requests of a project's repository (all, assigned to you,
  review requested); **Start Work** opens a linked Claude session that works on the item.
- ⏰ **Automations:** scheduled prompts (hourly, daily, weekdays, weekly) or GitHub triggers (new issue, new
  pull request) with Run Now and a run history.
- 🔎 **History search (⇧⌘H):** full-text search over your past Claude conversations; open a hit to jump to
  its session or resume it.
- 📊 **Dashboard (⇧⌘B):** mission control for every session at once: who is working, who is waiting on you,
  a scrubbable activity river, usage burn with a projection of when you'll hit the limit, today's edits and
  tool calls, the week's rhythm, automations, CI and connected phones.
- 🪄 **Skills:** browse, preview, create and trash your user, project and plugin skills.
- 🔄 **Restart Session (⌥⌘R):** quits `claude` and resumes the same conversation, so new MCP servers and
  settings take effect.
- ✏️ **Pencil (pen.dev):** sessions ClaudeDeck starts can use Pencil's design tools, and `.pen` files open in Pencil.
- 💻 **Plain terminals:** a shell in the project folder, optionally with a startup command such as
  `yarn start` that runs when the app launches. Optional Program Status shows whether its command is
  running, needs input, finished or failed (OSC 7501 and shell integration).
- ☁️ **iCloud sync (optional):** your project list and groups stay in sync across your Macs.
- 🎨 Light and dark themes, terminal zoom (⌘+ / ⌘- / ⌘0), and ⌘V to paste images into Claude.
- ⌨️ Terminal keys like Terminal.app: ⌘F find (⌘G next), ⌘K clear, ⌘⌫ delete to line start.
- 🌐 **English and Turkish.** The app follows your system language. To choose one just for ClaudeDeck,
  go to System Settings › General › Language & Region › Applications.

## Install

1. Download the latest `ClaudeDeck-<version>.dmg` from [Releases](../../releases/latest).
2. Open the DMG and drag **ClaudeDeck** into **Applications**.
3. Launch it. On first launch the Claude Code hook is added to `~/.claude/settings.json`
   (a backup is made first; see below).

The app is signed with a Developer ID and notarized by Apple, so Gatekeeper won't warn you.

### iPhone and iPad

ClaudeDeck for iPhone and iPad is in public beta on TestFlight: **[join the beta](https://testflight.apple.com/join/SExEqeC8)**. It pairs with
ClaudeDeck on your Mac over Tailscale (Settings › Remote) and needs the same version on both. See
[Mac Screen](#mac-screen-iphone-and-ipad-app), [In-app Tailscale](#in-app-tailscale-iphone-and-ipad-app)
(reach the Mac without the Tailscale app's VPN) and the [privacy page](https://mstfmedeni.github.io/claudeDeck/privacy.html).

### Requirements

- macOS 15 (Sequoia) or later
- [Claude Code](https://docs.claude.com/en/docs/claude-code) installed, with `claude` available in your login shell
- `jq`, which ships with macOS 15 as `/usr/bin/jq`
- Optional:
  - Git status marks and file history need the Command Line Tools (`xcode-select --install`) or Homebrew git.
    Without either, these features stay off quietly.
  - Opening files in an external editor needs VS Code, VS Code Insiders or VSCodium. The built-in editor
    needs nothing.
  - GitHub links need the [GitHub CLI](https://cli.github.com) (`gh`), signed in with `gh auth login`.
  - The Pencil integration needs the Pencil desktop app from [pen.dev](https://pen.dev).

## How status works (no screen reading)

1. On first launch, the ClaudeDeck hook is **added** to `~/.claude/settings.json`:
   - A `settings.json.claudedeck-backup-<time>` backup is made first.
   - Your other hooks are left alone, and the hook is never added twice.
   - Symlinked settings files keep their link.
   - To undo it, go to Settings › Claude Code hooks › Uninstall.
2. The hook is `~/.claude/deck/bin/deck-hook.sh`: plain `sh` plus `/usr/bin/jq`, about 40 ms per event.
   - It only acts in terminals ClaudeDeck opened, which carry `CLAUDEDECK_TERMINAL_ID`, and does nothing
     for `claude` running anywhere else.
   - It writes `~/.claude/deck/sessions/<session_id>.json` atomically.
3. The app watches that folder with a DispatchSource (no polling) and cleans up stale files.
4. Esc interrupts and permission denials don't fire hooks, so they are picked up instantly from the
   session transcript's `[Request interrupted by user…]` entry instead.
5. Parallel tools: while a permission prompt is open, another tool finishing doesn't flip the state
   back to "running".

| Event | State |
|---|---|
| UserPromptSubmit, PreToolUse, PostToolUse(Failure), permission answered | 🟢 Running |
| PermissionRequest, Notification `permission_prompt` | 🔴 Needs permission |
| AskUserQuestion (PermissionRequest/PreToolUse), Notification `elicitation_dialog` | 🔴 Asking a question |
| Stop, StopFailure, Notification `idle_prompt`, interrupt/deny in transcript | 🟡 Your turn |
| SessionEnd / process exited | ⚪️ Stopped |

## Features

### Sessions
- **New Claude session:** use the **+** on a project header, the context menu, or ⌘T. You can run as
  many sessions per project as you like.
  - Names come from the project (`claude --name "<project>"`, then `"<project> · 2"`) and show up in
    remote control too.
  - Renaming is forwarded to the running session with `/rename`.
- **Resume a previous conversation:** project menu › Resume Previous Conversation…, which lists
  transcripts from `~/.claude/projects`.
- **Persistence:** sessions that were open when you quit come back on launch with
  `claude --resume <id>` and carry on as they were.
  - A session that was **working** when ClaudeDeck quit (or crashed) picks up where it left off:
    it gets "Continue where you left off." (or your own message from Settings). Sessions waiting on you
    (your turn, a question or a permission on screen) get nothing, so nothing is decided for you, unless
    you set Settings › Sessions › "Send it to" to "All resumed sessions".
  - Selecting a stopped session resumes it.
  - Sessions you closed with `/exit` or End Session come back when you choose Resume.
- **Auto /compact (off by default):** when turned on, `/compact` is sent to a resumed session whose context is above the threshold.
  - The threshold is measured in real context tokens: `input + cache_read + cache_creation` of the last
    assistant message, not the transcript file size.
  - Configurable in Settings: 50K to 1M tokens, 200K by default.
- **Separate worktree:** project menu › New Claude Session (Separate Worktree)…, available in git repos only.
  - Runs `claude --worktree <name>` in its own git worktree.
  - The real folder is learned from the hooks' `cwd`, and resuming runs there.
- **Restart Session (⌥⌘R):** quits the session's `claude` and starts it again in the same pane, resumed
  into the same conversation. Use it after adding an MCP server or changing settings or `CLAUDE.md`.
  - File › Restart All Claude Sessions does it for every running Claude session. It asks before
    interrupting sessions that are working, and can skip them.
  - On a plain terminal, Restart Terminal runs the shell and its startup command again.
- **Context menu:** Open Beside / Close Pane, Allow / Deny (when waiting), End Session, Resume,
  Restart Session, Start Fresh, Rename, Link GitHub Issue or PR…, and End and Remove. End and Remove asks
  first and never deletes Claude's history.

### Keep sessions running when ClaudeDeck quits (off by default)

Settings › Sessions › "Keep sessions running when ClaudeDeck quits" moves new sessions out of the app
into a small background helper, `claudedeck-ptyd`. The helper owns their terminals (ptys) and
processes, so quitting, a crash or an update of ClaudeDeck no longer ends them.
- **At launch** ClaudeDeck asks the helper which sessions are still alive and reattaches to them: the
  last 4 MB of each terminal's output is replayed, then it streams live. A session that is still alive
  is never resumed with `claude --resume`; only sessions the helper no longer has go through the usual
  resume path. While it runs, a session ClaudeDeck shows as stopped although its process is still
  alive in the helper (it lost track of it) is attached again within two minutes (Activity Log), so
  its status, `resume` and simulator holds follow the real process.
- **Turning it on** affects sessions started afterwards; open ones stay where they are. **Turning it off**
  asks whether to keep the helper's sessions until they end or end them now.
- **Quitting** disconnects from the helper; the quit question says so.
- **If the helper dies**, its sessions get SIGHUP and end. ClaudeDeck notices the dropped connection and
  resumes them once their old processes are gone, so nothing runs twice. A process that survives (it
  ignored SIGHUP) is left alone, and a banner offers **Restart Helper (Restarts Sessions)**.
- **Updates:** the helper updates itself in place without interrupting anything. When an update
  replaces its binary (it checks every few seconds), or the updated app asks it to, it checks that the
  new file is a newer build signed by the same developer (its designated requirement) and re-execs
  into it: same process, so every session keeps its process, pid, terminal and scrollback; the app
  reconnects within a moment and reattaches them. Its code then matches its file on disk again, so
  privacy grants (Full Disk Access) keep applying (an outdated helper running old code after an
  update loses them). If anything in that handover fails, the helper keeps running as it was and
  logs why in `ptyd.log`.
  - A helper from before this (0.6.12 and older) can't: it needs one restart, which resumes its
    sessions. Settings › Sessions › "Restart an outdated helper when its sessions are quiet" (on by
    default) does it right away if the old helper already lost disk access after the update (working
    Claude sessions get up to a minute to finish their turn), else once nothing happens in them for a
    while (30 minutes at most), and posts a notification; otherwise a banner offers **Restart
    Helper (Restarts Sessions)**. With no session in it, it is replaced at once.
  - With an incompatible helper, its sessions are shown read-only with a banner. **Restart Helper
    (Restarts Sessions)** is always in Settings › Sessions while the helper runs.
- **Privacy (Full Disk Access):** macOS treats the helper as its own app, so ClaudeDeck's Full Disk
  Access or Desktop grant doesn't cover the sessions in it (they get "Operation not permitted"). Settings
  › Sessions shows the helper's access (Full / Desktop only / None / Unknown), compared with the app's;
  when the helper lacks what the app has, **Open Settings and Copy Path** copies the helper's path
  (`ClaudeDeck.app/Contents/MacOS/claudedeck-ptyd`) and opens Full Disk Access: + › ⌘⇧G › paste ›
  Open. A new grant applies once the helper restarts.
- Sessions survive the app, not a restart of the Mac or logging out. Phones and other Macs (remote mode)
  see them while ClaudeDeck runs, as before.
- The helper is a launch agent registered with macOS (it shows under ClaudeDeck in System Settings ›
  General › Login Items) and listens on `ptyd.sock` (mode 0600, same user only) in the app's
  Application Support folder. Idle, it uses no CPU.

### Plain terminals
- Open one with the terminal icon on a project header, context menu › New Terminal, or ⌥⌘T. It starts
  a login shell in the project folder.
  - Terminals show a blue "Terminal" tag and the current terminal title.
  - They don't count toward status or notifications, unless Program Status is on (below).
- **Startup command** (e.g. `yarn start`): typed and run every time the terminal opens.
  - It stays in history, and Ctrl+C doesn't close the terminal.
- **Start when the app launches:** on by default for terminals with a startup command.

#### Program Status (optional)
Plain terminals can show what their program is doing, like Claude sessions do: **Running**,
**Needs input**, **Finished** or **Failed (exit N)**. A terminal that needs you, or whose command
finished while you weren't looking, lands in "Waiting for you", counts in the menu bar and the Dock
badge, sends a notification, and shows up on the phone.

- **Off by default.** Turn it on for every terminal in Settings › Terminals › "Show Program Status in
  terminals", or for one terminal from its menu › Show Program Status. Off, a terminal is exactly as
  before: its output isn't looked at and nothing is added to its shell.
- **Programs can report it themselves** with OSC 7501, the
  [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status):
  `ESC ] 7501 ; state=working:msg=<base64> ESC \` (states `idle`, `working`, `done`, `blocked`,
  `error`, `clear`; `kind=permission|question|auth` with `blocked`; `id` for child records).
  - A blocked record wins, then a working one; `done` / `error` show as Finished / Failed; `idle` shows
    the plain Terminal tag.
  - Like the spec says, a new prompt or the process ending drops `working` and `blocked`; results stay.
  - ClaudeDeck answers the `ESC ] 7501 ; ? ST` query. `progress` is read but not shown.
  ```sh
  printf '\033]7501;state=blocked:kind=question:msg=%s\033\\' "$(printf 'Deploy to prod?' | base64)"
  ```
- **Shell integration** covers everything else: in zsh and bash, ClaudeDeck marks each command with
  OSC 133 (`C` when it runs, `D;<exit code>` when it ends, `A` at the prompt), so a build or a test run
  goes Running → Finished, or Failed with its exit code. Shells that emit OSC 133 themselves work too.
  - Your dotfiles aren't changed. zsh starts with `ZDOTDIR` pointing at a small folder of ClaudeDeck's
    whose `.zshenv` puts your `ZDOTDIR` back, loads your `.zshenv` and adds two hooks; zsh then reads
    your `.zprofile`, `.zshrc` and `.zlogin` as usual. bash starts with `--init-file`, which reads the
    files a login bash would (`/etc/profile`, then `~/.bash_profile`, `~/.bash_login` or `~/.profile`)
    and adds the hooks; an existing DEBUG trap (bash-preexec) is left alone.
  - A terminal `claudedeck open` starts with a command marks that command too, and the shell it
    becomes afterwards keeps the hooks (zsh and bash).
  - ServerPlan terminals: OSC 7501 from programs on the server (the integration can't reach the
    remote shell).
  - It applies when the terminal starts: after turning Program Status on, Restart Terminal. OSC 7501
    works at once.
  - A command stopped with Ctrl+C (exit 130) shows nothing; an empty line isn't a command.
- **No "needs input" guessing.** Only a program can say it waits for input (OSC 7501 `blocked`): a
  quiet process could be a server waiting for requests or a prompt waiting for you, and telling them
  apart would mean polling every terminal's process, which costs CPU while idle.
- The status changes only when the state does (a new message at most once a second), never for each
  piece of output.
- **Phone and other Macs:** the terminal stays a terminal; its status comes as an extra field (older
  versions ignore it) and in the detail text, so older phones show "Failed (exit 1) · …" under it.

### Permissions and notifications
- **Notifications** for permission prompts, questions and finished turns, with the tool and its
  command or file.
  - Skipped when that terminal is already visible, and for things you did yourself, like Esc or Deny.
  - Clicking one brings the app forward and selects that session.
- **Allow / Deny** appears in the notification, the Waiting for you tray, the pane header and the context menu.
  - The app types the key you would press (Allow = `1`, Deny = Esc).
  - It only sends it if the session is still waiting on the same prompt.
  - Questions and plan approval (ExitPlanMode) are excluded.
- **Dock:** the badge shows how many sessions are waiting. The icon bounces until you return for a
  permission prompt or question, and once when a session finishes.
- **Menu bar:** waiting, running and your-turn counters. Click for the session list.
- **Widget:** right-click the desktop › Edit Widgets… › ClaudeDeck. The app must have been opened at
  least once.
  - Small size shows the counters; medium shows the first four sessions that need attention.
  - Clicking one opens that session (`claudedeck://session/<uuid>`).

### Sidebar
- **Rows stay put.** The sidebar never reorders itself because a status changed; the status shows in
  place (dot, tag, badges).
  - **Pinned**, then **Active** (projects and groups with a running terminal, in the order they became
    active), then **Inactive** (everything else, in its saved order, collapsible). Headers show counts.
  - A project entering or leaving Active, or a session appearing on its own (automations, iCloud sync),
    waits while the pointer is over the sidebar and for 1.5 s after it leaves or after your last click (never longer than 10 s),
    so a row never jumps away just as you click it. What you do yourself (clicking, menus, dragging,
    the filter, opening and closing) applies right away.
  - Groups and projects only open and close when you do it. Closed ones show badges: 🔴 waiting on you,
    🟢 working, 🟡 finished and not seen yet.
- **Waiting for you:** a tray docked at the bottom of the sidebar, hidden when nothing needs you. It
  slides up with the sessions asking for permission or a question (red, first) and the ones that finished
  while you weren't looking, with the message and **Allow** / **Deny** buttons. It never moves the list
  above, has its own scroll (up to ~40% of the sidebar) and folds away with its chevron. Clicking a row
  selects the session and scrolls the list to it.
- **⌘J** (Window › Next Session Waiting for You) selects the next waiting session in tray order, shows
  the Sessions tab and scrolls to it, opening its project or group if needed. It beeps when nothing is
  waiting.
- **Filter** at the top: **All | Waiting N | Working N**. Waiting = sessions that need you; Working =
  running or blocked sessions. A filter hides everything else, including Inactive. It is remembered.
- **One row per single-session project:** status dot, project name (plus the session's name when it says
  more), status tag, detail and time. Right-click has the session's menu and the project's under
  **Project**; hover for the **+** menu. Projects with several sessions or a worktree session keep a
  header with their sessions below.
- **Status tags:**
  - 🟢 Running (flowing dots)
  - 🔴 Needs permission / Asking a question (pulsing)
  - 🟡 Your turn — only until you've looked at it. After that it's quiet: a hollow grey dot and the time,
    no tag.
  - ⚪️ Stopped
  - 🔵 Terminal

  A row briefly glows when its state changes.
- Clicking a project header opens its latest session and points the Files panel at it; clicking a
  single-session row selects (and if needed resumes) that session.
- **Groups:** "Active" header **+** › New Group….
  - Assign several projects at once with Choose Projects….
  - Change a group's color and name from its context menu.

### Side-by-side panes
- Open a session next to another one in any of these ways:
  - Drag it onto the left or right half of the terminal area.
  - Use context menu › Open Beside.
  - Open all of a project's sessions side by side from its menu.
- Up to four panes; drag the divider to resize.
- Each pane header shows the name, state, Allow/Deny, and ✕. ✕ only closes the pane; the process keeps running.
- The layout persists.

### Tabs
- The toolbar shows tabs in place of the window title once anything besides Sessions is open:
  - **Sessions** is always the first tab (⌘1), titled with the focused session's name: the sidebar's
    sessions and panes, as before.
  - **Files** open in the built-in editor, **diffs** from Changes open full width, and **Automations** has its own tab.
- **Preview tabs:** files opened from Quick Open or Find in Files, and diffs clicked in Changes, open in a
  preview tab (in italics) that the next one replaces. Editing it, or choosing Keep Open, keeps it.
  Double-click in the Files panel opens a permanent tab.
- ⌘1 to ⌘9 select tabs, ⌃Tab / ⌃⇧Tab move between them, ⌘W closes the current tab. Drag tabs to reorder them.
- Tab menu: Close Tab, Close Other Tabs, Close Tabs to the Right, Open in Separate Window, Copy Path,
  Reveal in Finder.
- Open tabs come back after a restart. Settings › Editor › "Open files in separate windows instead of tabs"
  gives every file its own window instead.

### Built-in editor
- Double-click a text file in the Files panel (or pick Open in Editor) to edit it. Quick Open, Find in Files
  and Changes open files the same way.
- Syntax colors for Swift, JavaScript/TypeScript, JSON, Python, Go, Rust, shell, YAML, Markdown, HTML/XML,
  CSS and C-family files. Line numbers, auto-indent, wrap lines, and the standard find bar with replace (⌘F).
- ⌘S saves; closing a tab or quitting with unsaved changes asks first.
- If the file changes on disk (for example, Claude edits it), the editor reloads it. With unsaved edits of your
  own, a bar offers **Reload** or **Keep Mine**.
- **Add to Claude** inserts `@path` into the selected session, or `@path#L10-20` with the selected lines.
- Settings › Editor: font size, wrap lines, and whether double-click uses the built-in editor at all. Files
  over 8 MB and binary files open in their default app.

### Changes (⌘⇧G)
- The right panel's **Changes** side (or ⌘⇧G) shows the selected project's branch, staged and unstaged files,
  and conflicts. It updates as files change.
- Click a file to open its diff as a full-width tab. Stage, unstage or discard a whole file, every file, or a
  single hunk. Discarding asks first; new files go to the Trash.
- **Commit** with an optional **Amend**, or Commit & Push. Push, pull (fast-forward only) and Publish Branch.
- ✨ **Generate Commit Message:** your `claude` (`claude -p`) reads the staged diff and writes the message.
- Right-click a line in a diff › **Ask Claude about This Line…** sends `@path#L<line>` with your question
  to the selected session. Copy Line and Open File are in the same menu.
- Click the branch name to switch branches: local and remote branches with search, and **Create Branch from
  Current HEAD…** (names checked against git's rules). A remote branch is checked out as a local tracking
  branch. With uncommitted changes you're offered **Stash & Switch**; the stash is kept for you to apply later.
- The clock menu in the branch header opens two tabs:
  - **History:** a commit graph with lanes for HEAD, its upstream and the default branch (latest 500 commits,
    with branch and tag labels). Click a commit for its message, changed files and each file's diff.
  - **Worktrees:** every worktree of the repository (`git worktree list`) with its branch, uncommitted
    changes and the ClaudeDeck sessions using it. Start or show a session in it, reveal it in Finder,
    remove it (asks first, and warns with **Remove Anyway** when it has uncommitted changes; the main working tree
    can't be removed) or prune stale entries.

### Agents (⌘⇧A)
- The **Agents** side of the right panel (or ⌘⇧A) shows what the selected Claude session's subagents are
  doing, read live from its transcript: a tree of the agents it launched (type, description, running / done /
  failed / stopped, duration, tool calls and the token total Claude reports when an agent finishes), nested
  when a subagent launches agents of its own. Click an agent to see the start of its prompt.
- **Timeline:** one lane per agent over the last 30 minutes, with bars where it was active.
- **Activity:** the latest tool calls and agent starts and stops; it follows new events while you're at the bottom.
- It follows the selected session (sidebar, pane click, ⌘J); plain terminals show an empty panel.

### Files panel (⌘⇧E)
- A live tree of the last clicked project, or the selected session's worktree.
  - It follows changes on disk as they happen (FSEvents), including git operations.
  - Files your `.gitignore` ignores, plus `.git`, `node_modules`, `.build` and the like, are hidden. The eye
    icon shows hidden files; the ⋯ menu shows ignored ones.
- **Git:**
  - Modified files are shown as orange **M**, new ones as green **A/?**, deleted or conflicted ones in red.
    Folders containing changes are dotted.
  - Selecting a file shows its commit history. Click a commit for the file's diff; uncommitted changes
    are at the top.
- Click to select (⌘-click for several). Double-click opens the file in VS Code, or in the default app if
  VS Code isn't installed.
- **Context menu:** Open in Editor, Open in VS Code, Open, Reveal in Finder, Add to Claude (`@path`), Copy Path,
  Copy Relative Path, New File / New Folder, Rename, Duplicate, Cut / Copy / Paste, Move to Trash.
- Drag files onto a folder to move them, or drop files from Finder to copy them into the project.
- **Quick Open (⌘P):** type part of a file name; ↩ opens it, ⌥↩ adds it to Claude.
- **Find in Files (⌘⇧F):** searches file contents with `git grep`, untracked files included. Click a match to
  open the file; ⌥-click adds `@path#L<line>` to Claude.
- **Drag a file onto a terminal pane:**
  - In Claude it's added as `@relative/path`. Images use the full path, so Claude attaches them as images.
  - In a plain terminal the escaped path is typed.

### GitHub issues and pull requests
- Session menu › **Link GitHub Issue or PR…** takes a URL or `owner/repo#123`. **Link PR for Current Branch**
  finds the pull request of the branch the session is on.
- The badge next to the session name shows `PR #42` or `#118` in the item's color: green open, purple
  merged, red closed, grey draft. A dot means it changed since you last looked.
- Click the badge for the title, labels, description, CI checks, review decision and the latest reviews and
  comments. **Send to Claude** types the link into the session; **Add Comment…** posts a comment.
- ClaudeDeck checks linked items every minute while it is in front, and notifies you when a pull request is
  merged or closed, CI fails or passes, a review arrives, or new comments come in.
- When checks fail, the popover lists them. **Fix with Claude** on a GitHub Actions job fetches its failing log
  (`gh run view --log-failed`, the last part of it) and sends it to the session with an instruction to fix the
  failure. A job gets the button once; a re-run that fails again can be fixed again.
- Everything goes through your own `gh` CLI and its login. Without `gh`, the popover explains how to set it up.

### Claude usage meter
- The bottom of the sidebar shows your Claude plan's 5-hour and weekly usage with the time left until each
  resets (for example `5h 62% · 1h 20m`). Click it for details; the menu bar window shows the same summary.
- It uses the login Claude Code already has (the "Claude Code-credentials" Keychain item, or
  `~/.claude/.credentials.json`) read-only: ClaudeDeck never refreshes, changes or stores that token. It asks
  every 5 minutes while the app runs, less often after errors. Without a Claude plan login (or once the token
  has expired, until Claude Code renews it) the meter simply stays hidden.
- **Continue after the limit:** when a session stops with "You've hit your session limit · resets 3:20am",
  ClaudeDeck sends it the continue message once the limit has reset (once per limit, only if the session is
  still sitting at its prompt). Turn it off in Settings › Sessions › "Continue sessions when the usage limit
  resets". Only limits hit while ClaudeDeck is running are noticed.
### GitHub Inbox
- Open it from the tray button at the bottom of the sidebar or File › GitHub Inbox…. It opens as a tab.
- Pick a project: the Inbox lists the open issues or pull requests of its GitHub repository: all of them,
  the ones assigned to you, or pull requests waiting for your review. It refreshes every 90 seconds while
  the tab is showing.
- Select an item for its description, labels, CI checks and latest activity. **Start Work** creates a Claude
  session in the project (or in a new git worktree), links the item to it and asks Claude to work on it.
  Failed checks of a pull request have **Fix with Claude** here too (sent to the linked session, or a new one).

### Automations
- Open them from the clock button at the bottom of the sidebar, File › Automations… or the menu bar. They open as a tab.
- An automation is a prompt, a project and one or more triggers: every hour at a minute, every day, every
  weekday, or every week at a time. Without a trigger, it runs only with **Run Now**.
- GitHub triggers start a run when a **new issue** or **new pull request** is opened in the project's
  repository, optionally only with a label or from an author. ClaudeDeck checks every 2 minutes with your `gh`;
  items that were already open when the trigger started watching never run it, and each item runs once. The
  run's prompt is the automation's prompt followed by the item's number, title and link, and the item is
  linked to the run's session.
- Each run starts a Claude session in the project folder or in a new git worktree, and either starts fresh or
  continues the last run's session.
- Templates: Find critical bugs, Audit dependencies, Test health, Triage TODOs, Weekly changelog.
- **History** lists every run with its status (Succeeded, Failed, Skipped…) and opens its session.
- Automations run only while ClaudeDeck is running. A run the Mac slept through is skipped once it is older
  than the "If missed" limit. Keep the app in the menu bar and open it at login to never miss one.

### Dashboard (⇧⌘B)
- File › Dashboard (⇧⌘B) opens it as a tab. Everything on it updates live while it's on screen and stops
  completely while it's hidden or closed.
- **Now:** how many Claude sessions are working, waiting on you and finished but unseen, and the lines Claude
  changed today.
- **Activity river:** one lane per session over the last 1, 3, 12 or 24 hours, colored by state (working,
  permission, question, your turn). Hover to scrub through time; click a lane to open that session.
- **Waiting on you:** blocked sessions, longest wait first, with how many prompts you answered today and your
  median response time. Click one to open it.
- **Usage burn:** the 5-hour and weekly windows with the current pace and when it would hit the limit, before
  or after the reset.
- **Today's edits** (most-edited files open in the editor), **tool calls**, the **week's rhythm** (a heat map
  of activity per hour) and **tokens out** per project.
- **Automations** (recent runs, next run), **pull requests and CI** of linked sessions (click to open on
  GitHub) and connected phones.
- State changes are recorded as they happen (no polling) and kept for a week; counts come from the session
  transcripts, read only while the dashboard is shown and only what was appended since the last read.

### Search conversation history
- File › Search Conversation History… (⇧⌘H) opens the Search tab. It searches what you and Claude wrote in
  `~/.claude/projects` (tool output, thinking and attachments are skipped), in the selected session's project
  (and its worktrees) or in all projects. Results stream in newest first, with the matches highlighted.
- Double-click a result: if a session already has that conversation it is selected (and resumed if stopped);
  otherwise a new session resumes it with `--resume`, in its worktree or subfolder when it ran in one. A
  conversation from a folder that isn't a project yet offers to add it.
- Large histories are read line by line; the first 200 matching conversations are shown.

### Skills
- File › Skills… opens the Skills tab: your skills (`~/.claude/skills`), the selected project's
  (`.claude/skills`) and those of installed plugins (read-only), each with a badge, its description and a
  rendered preview of `SKILL.md`.
- Open in Editor, Reveal in Finder, **New Skill…** (a folder with a `SKILL.md` template) and Move to Trash.
  The list follows changes on disk.

### Simulators (optional)
- Off by default: turn it on in Settings › Simulators, then File › Simulators… opens the Simulators tab.
- Lists the iOS, watchOS and visionOS simulators from `xcrun simctl list -j`, running ones first, with
  Boot, Shut Down, Open in Simulator and Erase (asks first; a running simulator is shut down before).
- Memory of a running simulator is the sum of `phys_footprint` over its `launchd_sim` and every process
  below it (the measure simslim's `measure` uses), read with `proc_pid_rusage`, no shelling out.
- The session using a simulator is inferred from the processes: a session's process tree (xcodebuild,
  simctl, axe, test runners, MCP servers…) is scanned for a known device UDID in the arguments or
  environment, an xcodebuild `-destination name=…` that matches exactly one device, or simctl's `booted`
  when only one simulator runs. The link opens the session; the last one seen is kept. Commands that
  already finished, and Xcode or other apps, can't be traced; the row then says so.
- With [simslim](https://github.com/MobAI-App/simslim) installed, the row's menu also offers Slim (keeping
  the categories push notifications, widgets and WatchConnectivity need) and Restore Stock Services.
- Nothing runs while the tab is closed or no window is visible; while shown it samples every 3 s and
  re-reads the device list when the set of running simulators changes (at most every 30 s otherwise).

### Pencil (pen.dev)
- If the Pencil desktop app is installed, new and resumed Claude sessions started by ClaudeDeck get its MCP
  server (via `--mcp-config`), so Claude can work with your designs. Your global Claude configuration is not
  changed.
- A **Pencil** tag in the pane header marks those sessions. Sessions that were already running need a
  Restart Session to pick it up.
- `.pen` files open in Pencil from the Files panel. Turn the integration off in Settings.

### Terminal
- Full keyboard support, colors, shortcuts, resizing and copy/paste. Switching panes or sessions never
  kills processes.
- **Zoom:** ⌘+ / ⌘- / ⌘0 or pinch on the trackpad. The zoom level is remembered.
- **Theme:** System / Light / Dark in Settings; terminal colors follow.
- **⌘V with an image** on the clipboard attaches it to Claude as an image, as Terminal.app does.
  Files copied in Finder are pasted as paths.
- **⌘-click links and paths** in the output: URLs open in the browser; a file path (like
  `promo-video/out/promo.mp4` or `src/app.ts:42`) is resolved against the session's project folder and
  shown in Finder. A bare file name, like `promo.mp4` in Claude's `[file] promo.mp4`, is found through the
  paths in the session's transcript, then by searching the project. ⌘⌥-click opens the file itself (text
  files in the built-in editor).

### Updates
- ClaudeDeck checks for a new version at launch and once a day, and offers to install it: the new version
  is downloaded, verified and installed, then the app relaunches. **ClaudeDeck › Check for Updates…**, the
  ⬇︎ button in the menu bar window and Settings › General check on demand; automatic checks can be turned off there.
- Updates come from the [project site](https://mstfmedeni.github.io/claudeDeck/appcast.xml) and GitHub Releases
  via [Sparkle](https://sparkle-project.org). Each update is signed; one that isn't signed with ClaudeDeck's key is refused.

### Settings (⚙︎ or ⌘,)
- Launch at login (the app must be in `/Applications`).
- Resume sessions on launch, auto /compact and its token threshold.
- Notifications and Dock bounce, theme, and keeping the app in the menu bar when the window is closed.
- Terminals: Program Status for plain terminals (off by default).
- Editor: built-in editor on or off, separate windows instead of tabs, font size, wrap lines.
- Pencil: connect Claude sessions to Pencil, with its status.
- iCloud sync (below).
- Claude Code hooks: status, reinstall, uninstall.

### Mac Screen (iPhone and iPad app)

The iOS app has a **Mac Screen** entry at the top of its sidebar: the paired Mac's screen, through
macOS Screen Sharing (turn on System Settings › General › Sharing › Screen Sharing on the Mac).
Going back to a session leaves the screen connected, so returning to it doesn't reconnect.
`claudedeck://screen` opens it straight away (this network's address first, then Tailscale), and
`vnc://host` links open there too. It's built on
[open-screen-sharing](https://github.com/nekohasekai/open-screen-sharing) by nekohasekai (GPL-3.0;
the build uses the fork [mstfmedeni/open-screen-sharing](https://github.com/mstfmedeni/open-screen-sharing),
branch `claudedeck`, as a git submodule). ClaudeDeck isn't affiliated with or endorsed by that project.

### In-app Tailscale (iPhone and iPad app)

Settings › **In-App Tailscale** (off by default) gives the app its own Tailscale node, built in with
Tailscale's [libtailscale](https://github.com/tailscale/libtailscale) (TailscaleKit), so the phone
reaches the Mac's Tailscale address without the Tailscale app's VPN being on. It runs in userspace,
so it works next to any other VPN profile.

- **Covers** the remote connection: sessions, conversations, terminals, edits, files and pairing.
  **Mac Screen doesn't use it yet** (it still needs the Tailscale app or the same network).
- **Sign in** once with **Sign In to Tailscale**: Tailscale's login page opens in the app; no auth
  keys. The status shows the node's tailnet IP. **Sign Out of Tailscale** logs the node out and
  deletes its state (Application Support, not backed up). If the phone is offline then, remove
  the device in the admin console.
- **Device name:** `claudedeck-<device name>`, made DNS-safe (lowercase a–z, 0–9 and `-`, at most
  63 characters). iOS only tells apps the device's own name with an entitlement this app doesn't
  have, so it's usually `claudedeck-iphone` or `claudedeck-ipad`; Tailscale numbers duplicates.
- **Which way it connects:** this network's addresses (Bonjour, LAN) always go through the system,
  as before. For the Mac's tailnet address (100.64.0.0/10, `fd7a:115c:a1e0::/48`, `*.ts.net`) the
  system gets a short try first (about 2 seconds; the Tailscale app may be on), then the in-app node.
  It doesn't judge from routes or interfaces, because another VPN can claim 100.64.0.0/10. The way
  that worked is remembered for the current network and forgotten when the network changes. With
  the setting off nothing changes and TailscaleKit is never started.
- The node only ever connects to the Mac's ClaudeDeck port (47821); the Mac side is unchanged.

**The tag.** Every in-app node registers with the ACL tag `tag:claudedeck`, so the tailnet's policy
decides what it can reach. Tagged devices belong to the tag, not to a user, and have **key expiry
off by default**, so there's no re-login every ~180 days. A tag can only be applied by its owners:
add this to your tailnet policy (Tailscale admin console › **Access controls**) before signing in,
or the sign-in fails with a message pointing here. The rest limits the phone to the Mac's
ClaudeDeck port (replace `100.101.102.103` with your Mac's Tailscale IP):

```jsonc
"tagOwners": {
  "tag:claudedeck": ["autogroup:admin"],
},
"hosts": {
  "claudedeck-mac": "100.101.102.103",
},
"nodeAttrs": [
  // Optional: in-app nodes get addresses from a small, recognisable range.
  {"target": ["tag:claudedeck"], "ipPool": ["100.81.1.200/29"]},
],
"grants": [
  {"src": ["tag:claudedeck"], "dst": ["claudedeck-mac"], "ip": ["tcp:47821"]},
],
```

This grant covers only the remote connection. Mac Screen (macOS Screen Sharing) is separate and
isn't covered by it.

### Dashboard, servers and simulators (iPhone and iPad app)

With a Mac on this version the phone shows more of it; an older Mac doesn't send these and the app
looks as before.

- **Program Status:** terminals show the Mac's badges (Running, Needs input, Finished, Failed (exit N))
  in the list and the session header. A blocked terminal, or one whose command finished or failed while
  you weren't looking, is in "Waiting for you"; opening it marks it seen.
- **Dashboard card** at the top of the session list: working, waiting on you, your turn, lines today,
  and the 5-hour and weekly usage with the time the limit hits at the current pace. Tap it for the full
  card with who is waiting and for how long (tap one to open it). On iPad it opens in the detail column.
- **Servers** (with ServerPlan set up on the Mac): each server's health, its projects with their last
  deploy, deploys in progress and failed ones. **Fix with Claude** on a failed deploy asks the Mac to
  start it (the same flow as on the Mac); the session opens on the phone. Deploy and restart stay on
  the Mac.
- **Simulators** (with Settings › Simulators on, on the Mac): running simulators and ones a session used,
  with memory and the sessions using them. Read-only.
- The Mac builds these only while a phone (or another Mac) is connected: the dashboard at most every
  5 s, today's line counts every 30 s, simulators every 10 s and ServerPlan's lists every 60 s. With
  nothing connected none of it runs.
- **Settings › Connection Log:** the last 50 connection attempts with the address, the way
  (local network, Tailscale, in-app Tailscale), the result and reason, how long each took, and the waits
  before the next try. Kept in memory only; **Copy** puts it on the clipboard for a support report.

## Agents (optional)

Ask other models about a session: a bot on this Mac behind a webhook (for example a Grok Bot
routine) or a Grok bot ClaudeDeck calls through the xAI API. Their answers come back as notes on
the Mac and the phone; nothing reaches Claude unless you send it on (or allow an agent to). An agent
gets the request, the last message and answer, the uncommitted diff and new files, with key- and
token-looking strings redacted; **Preview What's Sent…** shows exactly that. Agents can follow
chosen projects by themselves, and bots on this Mac can use a local API (127.0.0.1, bearer token).
A bot can also register itself through that API (`POST /v1/agents`); it gets nothing until you
approve it in Settings › Agents, the sidebar, the notification or the phone. Grok Bot agents register
without a URL, and you paste the routine's webhook URL and header in the approval form. A Claude session can ask
the agents you allow by itself (`claudedeck-ask`); their answers still come to you as notes.
Setup, payload and endpoints: [docs/agents.md](docs/agents.md).

**Command-line tool for sessions** (Settings › Agents, off by default): with it on, every session and
terminal ClaudeDeck starts can run `claudedeck`, with a token of its own:

```sh
id=$(claudedeck open --name "web dev" -- npm run dev)   # a terminal beside this session
claudedeck wait "$id" --timeout 600                     # until its command finishes
claudedeck capture "$id" --lines 40 --trim              # its screen as text
claudedeck send "$id" "npm test" --enter                # type into a terminal it opened
claudedeck list · notify "…" · ask "…" · skill setup    # sessions, a notification, a question, the Claude Code skill
```

Text for another Claude session becomes a note unless you allow sessions to type into Claude.
`claudedeck skill setup` installs a Claude Code skill that tells Claude when to use it. Commands,
token scopes and exit codes: [docs/agents.md](docs/agents.md#command-line-tool-for-sessions).

Two more settings there, both off by default, let sessions work on their own:

- **Sessions may add projects and start Claude sessions:** `claudedeck projects`, `project add PATH
  [--create]` and `new [--project P] [--prompt TEXT] [--worktree NAME]`. No prompt per action; at
  most 5 new sessions in 10 minutes and 10 projects an hour per session, 8 started sessions
  running at once, each in the activity log and a notification.
- **Sessions may use ServerPlan:** `claudedeck server list`, `logs`, `deploy --wait`, … through
  ClaudeDeck, which keeps the ServerPlan token. Deploys start without asking; container actions,
  DNS record replacements and custom nameserver changes wait for your answer in a dialog.

## ServerPlan (optional)

ServerPlan is a self-hosted server panel. Connect it in Settings › ServerPlan with the panel's
address and an API token (create it in ServerPlan › Settings › API tokens). ClaudeDeck keeps the
token in the Keychain. The feature is off until both are set.

- **Sidebar › Servers:**
  - Each server has a health dot, plus live CPU, memory and disk.
  - Under each server: the projects deployed there with their last deploy, and the server's containers.
  - Nothing is fetched while the section is closed or no window is visible.
- **Terminal on a server:** right-click a server › **Open Terminal**.
  - It opens as a normal terminal session.
  - ServerPlan does the SSH, so ClaudeDeck never stores an SSH key or password. It only uses a
    single-use ticket that's valid for 60 seconds.
  - **Start Claude Code on …** appears only when the panel reports `claude` on that server.
- **Deploy, restart, start and stop:** these always show a confirmation first, with the panel's own
  summary of what will happen. A deploy's log streams live.
- **Notifications:** a failed deploy notifies on the Mac and, through the paired phone's push, on
  the phone. ClaudeDeck keeps one quiet event stream open while ServerPlan is set up.
- **Fix with Claude on a failed deploy:** it starts a Claude session in that project with the
  deploy log, as for a failed CI check.

The client is `ServerPlanClient` in ClaudeDeckCore (`Sources/ClaudeDeckCore/ServerPlan*.swift`).

For a local try-out, `CLAUDEDECK_SERVERPLAN_DEMO=1 tools/demo.sh` runs `tools/serverplan-mock.py` on
:5099. It has made-up servers, and their terminals are a local shell.

## iCloud sync (optional)

Turn it on in Settings › iCloud (off by default). No entitlement is needed; it is a plain file:
`~/Library/Mobile Documents/com~apple~CloudDocs/ClaudeDeck/projects.json`.

- **Synced:** groups (id, name, color) and projects (path, name, group, pinned). Paths under your home
  folder are stored as `~/…`.
- **Not synced:** sessions, panes, selection, settings, expanded state, terminal and Claude ids.
- **Merge:** projects are matched by path and groups by id. Missing items are added, and on conflict
  the most recent change wins.
- **Deletions don't propagate:** an item deleted on one Mac stays on the others. Sync never deletes
  local projects or sessions.

## Data

| What | Where |
|---|---|
| Projects, groups, sessions, panes, settings, GitHub links, automations and their run history | `~/Library/Application Support/ClaudeDeck/deck.json` |
| Dashboard history (session states, usage readings; one week) | `~/Library/Application Support/ClaudeDeck/dashboard.json` |
| Open tabs, panel layout | The app's preferences (`defaults read <bundle-id>`) |
| Live session states (written by the hook) | `~/.claude/deck/sessions/<session_id>.json` |
| Hook script | `~/.claude/deck/bin/deck-hook.sh` |
| settings.json backups | `~/.claude/settings.json.claudedeck-backup-<date>` |
| Widget snapshot | `~/Library/Group Containers/<team>.<bundle-prefix>.ClaudeDeck/widget-snapshot.json` |
| iCloud sync (if on) | `~/Library/Mobile Documents/com~apple~CloudDocs/ClaudeDeck/projects.json` |
| Conversation history | Claude's own location, `~/.claude/projects/<project>/<id>.jsonl` (read-only for ClaudeDeck) |
| Session helper socket, lock and log (if "Keep sessions running" is on) | `~/Library/Application Support/ClaudeDeck/ptyd.sock`, `ptyd.lock`, `ptyd.log` |

## Building from source

```sh
./build.sh           # release → build/ClaudeDeck.app (with widget and icon)
./build.sh debug     # debug build
./build.sh run       # build and (re)launch
./build.sh install   # build, copy to /Applications/ClaudeDeck.app and launch from there
swift build          # quick SwiftPM-only build (no widget)
swift test           # Core unit tests
xcodegen generate    # generate ClaudeDeck.xcodeproj from project.yml, then open it in Xcode
```

- `build.sh` builds with `xcodegen generate` + `xcodebuild`, because SwiftPM can't build app
  extensions such as the widget.
  - Without `xcodegen` (`brew install xcodegen`) it falls back to plain SwiftPM packaging, with no widget.
- The Xcode project is generated, so don't edit it by hand:
  - Change targets in `project.yml`.
  - Change the team, bundle id and version in `Config/Shared.xcconfig`.
  - On first open, Xcode asks you to "Trust & Enable" SwiftTerm's build plugin.
- UI strings live in string catalogs: `Support/Localizable.xcstrings` for the app and
  `Widget/Localizable.xcstrings` for the widget. Xcode adds new strings when you build in the IDE.
  To add a language, add translations there.
- The app icon is drawn in code: `swift tools/make-icon.swift Support` writes `Support/AppIcon.icns`
  and `Support/Assets.xcassets/AppIcon.appiconset`.
- The iPhone and iPad app links `TailscaleKit.xcframework` (In-app Tailscale), built from the
  `Vendor/libtailscale` submodule plus the patch in `Vendor/TailscaleKit/patches` (advertised ACL
  tags) by `Vendor/TailscaleKit/build.sh`. It needs [Go](https://go.dev/dl); `ios-release.sh`
  runs it, and it rebuilds only when the submodule or the patches change. The Mac app doesn't link it.

### Building with your own Apple account

The defaults use the official release team. To build on your own Mac:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # git-ignored
# DEVELOPMENT_TEAM = <your Team ID>      (a free Apple ID's personal team works)
# DECK_BUNDLE_PREFIX = com.yourname      (must differ from the official one)
./build.sh
```

The widget's App Group, the bundle ids and signing are all derived from these two values; nothing in
the code needs changing. Because the signature stays stable, macOS doesn't ask for folder or
notification permissions again after every build.

## Distribution

```sh
./make-dmg.sh    # test DMG from build/ClaudeDeck.app (unsigned)
./notarize.sh    # build → sign with Developer ID → notarize app and DMG → staple → verify
./release.sh     # notarize.sh + v<version> tag + GitHub Release (DMG and SHA-256 attached; asks before publishing)
```

- The version lives in one place: `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `Config/Shared.xcconfig`.
- Notarization needs a **Developer ID Application** certificate and a `notarytool` profile.
  - Both live only in the local keychain; the repository contains no signing keys or passwords.
  - If anything is missing, `notarize.sh` stops with an explanation before building or uploading anything.

## Code layout

- `Sources/ClaudeDeckCore/`: the UI-free, tested layer.
  - Hook script and `settings.json` merging (`HookScript`, `HookInstaller`)
  - State model (`SessionState`, `StatusDirectory`) and transcript reading (`Transcript`)
  - Persistence (`DeckData`)
  - File listing and git (`FileListing`, `Git`, `GitChanges`, `GitExplorer`, `UnifiedDiff`)
  - Tabs (`WorkspaceTabList`), editor text and syntax (`TextFileIO`, `SyntaxTokenizer`)
  - GitHub via `gh` (`GitHub`, `GitHubLink`, `GitHubInbox`), automations (`Automations`, `AutomationEvents`), restart and Pencil
    (`SessionRestart`, `PencilIntegration`)
  - iCloud (`DeckSync`) and the widget snapshot (`WidgetSnapshot`)
  - Session helper: protocol and scrollback (`PtydProtocol`), the helper itself (`PtydServer`), the app's
    connection (`PtydClient`) and the attach-or-resume decision (`PtydLaunchPlan`)
- `Sources/claudedeck-ptyd/`: the session helper's executable (bundled in `Contents/MacOS`).
- `Sources/ClaudeDeck/`: the SwiftUI app.
  - `AppModel` and `TerminalRegistry` (SwiftTerm, processes)
  - Views: `SidebarView`, `ContentView` (panes), `WorkspaceTabs` / `TabStrip`, `EditorWindow` /
    `CodeTextView`, `FileBrowser` / `ExplorerSearch`, `ChangesView` / `DiffTab`, `AutomationsView`,
    `GitHubLinkViews`, `InboxView`, `MenuBarViews`, `SettingsView`
  - `GitHubMonitor`, `AutomationScheduler`, `AppModel+Restart`, `PencilApp`
  - `AttentionCenter` (notifications, Dock) and `PermissionActions`
  - `WidgetBridge` and `DeckSyncController`
- `Widget/`: the WidgetKit extension. `tools/make-icon.swift`: the icon generator.
- `Tests/ClaudeDeckCoreTests/`: unit tests, including the real hook script against a real git repository.

## Development notes

### Demo mode

`./build.sh && tools/demo.sh` launches the app with made-up projects, groups and sessions in every state.
Use it for screenshots.
- The data lives in `/tmp/ClaudeDeckDemo` and is recreated on every run.
- Sessions run `tools/demo-claude.sh`, a stand-in that prints a canned conversation and reports a fixed
  state, instead of the real `claude`.
- GitHub links are answered by a stand-in `gh` that reads fixture files (made-up `acme/*` repositories).
  The demo also has automations with a run history, and staged and unstaged changes in `acme-storefront`.
- It turns the opt-in features on so they show (Simulators, Program Status on a terminal).
  `CLAUDEDECK_DEMO_DEFAULTS=1 tools/demo.sh` leaves them all off, as after an update.
- Demo mode never touches `~/.claude/settings.json`, your `deck.json` or iCloud.
- `CLAUDEDECK_DEMO_PERSIST=1` starts the demo with "Keep sessions running when ClaudeDeck quits" on.
  The demo's helper runs as a plain child process (never launchd) with its socket in the demo folder.
  `CLAUDEDECK_DEMO_KEEP=1 tools/demo.sh` relaunches on the existing demo data, so its sessions reattach.
  Use `CLAUDEDECK_DEMO_ROOT` to keep demos apart.

### Snapshot mode


`CLAUDEDECK_SNAPSHOT_DIR=<dir> open build/ClaudeDeck.app` enables end-to-end testing without the Screen
Recording permission:
- It periodically renders the windows to PNG and writes table row counts to `rows.txt`.
- It processes command files in `<dir>`:
  - `<session>.in` types text into that terminal (`<CR>`, `<ESC>` are supported).
  - `<session>.select`, `<session>.beside`, `<session>.paste`, `<session>.approve` / `.deny`,
    and `<project>.shell` trigger the matching actions.
  - `<name>.tab` opens a tab: `file<TAB><path><TAB><preview 0|1>`, `diff<TAB><repo><TAB><path><TAB><staged 0|1>`,
    `automations`, `sessions`, `simulators`, or `close-all`.
  - `<name>.inspector` (`files`, `changes`, `hide`), `<name>.quickopen` (the query), `<session>.github`
    (fetch its link) and `<session>.popover` (open the link popover).
  - `<name>.frame` (`x y w h`, screen points) sizes the main window, `<name>.scroll` (`x y` in the window)
    scrolls the view there to its end, and `app.quit` quits.
  - `ptyd.cmd` (`on`, `off-keep`, `off-end`, `restart`) drives the session helper without dialogs, and
    `screens.dump` writes every session's state and visible text to `screens.txt`.
  - Together with `screencapture -l <window id>` this takes screenshots without any clicks or keystrokes.
- The Liquid Glass sidebar renders blank in these snapshots; use `rows.txt` for it.

## License and legal

[MIT](LICENSE) © 2026 [CODE MAGNET YAZILIM LTD. ŞTİ.](https://codemagnet.co)
Third-party licenses: [Support/THIRD_PARTY_LICENSES.txt](Support/THIRD_PARTY_LICENSES.txt) (SwiftTerm, MIT; Sparkle, MIT).

**ClaudeDeck for iPhone and iPad (ClaudeDeckRemote) is distributed under the
[GNU GPL v3](Support/GPL-3.0.txt)**, because it includes
[open-screen-sharing](https://github.com/nekohasekai/open-screen-sharing) (GPL-3.0) for its Mac Screen
tab; its components' notices are in [Support/SCREEN_SHARING_LICENSES.txt](Support/SCREEN_SHARING_LICENSES.txt)
and in the app (Settings › Licenses). ClaudeDeck for Mac doesn't include it and stays MIT.

ClaudeDeck is an independent open-source project. It is not affiliated with, endorsed by or sponsored
by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic PBC.
