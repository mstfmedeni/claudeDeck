# Codex (OpenAI / ChatGPT account) in ClaudeDeck (owner request 2026-12-18)

Owner: "antigravity ayarlardan kapatılıp açılabilsin ek olarak gpt hesabı eklenebilsin lütfen".
Reading: a Settings switch per coding agent (Antigravity, Codex); Codex CLI added as a second
terminal agent like agy, with the ChatGPT account's sign-in state and quota. No multi-account
switching for Codex.

## What `codex` offers (codex-cli 0.162.0, npm, under ~/.nvm: resolve via the login shell)
- Interactive TUI, prompt is positional (`-i` is an image). `codex resume --last` (filtered by cwd)
  or `codex resume <id>`. `-m MODEL`, `-c model_reasoning_effort=…`, `-s read-only|workspace-write|
  danger-full-access`, `-a untrusted|on-request|never`, `--dangerously-bypass-approvals-and-sandbox`.
- Blocking prompts at start: an update offer (`-c check_for_update_on_startup=false`) and "Trust this
  folder?" in git repos (`-c 'projects={"<cwd>"={trust_level="trusted"}}'` for this run; the dotted
  `projects."<cwd>".trust_level` form does not work for paths with dots). ~/.codex/config.toml is
  never written.
- Status: no OSC 7501. The terminal title starts with a braille spinner (U+2800–U+28FF) while a
  turn runs, and drops it when the turn ends. That is the working/idle source.
- Headless: `codex exec --skip-git-repo-check PROMPT` (answer on stdout).
- Quota: `codex app-server` JSON-RPC (`initialize`, `initialized`, `account/rateLimits/read`):
  `rateLimits.primary/secondary` {usedPercent, windowDurationMins, resetsAt (epoch s)}, `planType`.
  Never log `accountId`.
- Account: `codex login status` ("Logged in using ChatGPT"), `codex login` (browser), `codex logout`.
  auth.json is never read.

## Plan
1. Settings: `antigravityEnabled`, `codexEnabled` (default on). Off: no new sessions (menus, phone,
   `claudedeck new --agent`, `claudedeck agy|codex run` via a marker file next to the script),
   the quota poller stops and its footer disappears. Existing agent sessions stay and restart.
2. `TerminalAgent.codex`: command line, title-based status, `claudedeck new --agent codex`,
   `claudedeck codex run|usage`, sidebar/menu/phone entries, quota footer + phone quota row.
3. Settings > Agents: Codex account row (status, Sign In opens a terminal running `codex login`,
   Sign Out).
