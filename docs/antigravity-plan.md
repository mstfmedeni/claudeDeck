# Antigravity CLI in ClaudeDeck (owner request 2026-12-15)

Owner: "ClaudeDeck ile artık Antigravity CLI da yönetebilmeliyim, alt ajan olarak verebilmeliyim,
Claude da alt ajan olarak verebilmeli, limitleri görmeliyim."

## What `agy` offers (1.5.30, Homebrew cask `antigravity-cli`, `/opt/homebrew/bin/agy`)
- Interactive TUI; `--conversation <id>` / `-c` resume; `--mode accept-edits|auto|plan`;
  `--model`, `--effort`; `--dangerously-skip-permissions`.
- Headless: `agy -p "<prompt>" --output-format json|stream-json [--print-timeout]`; exit 3 on
  print timeout with an `AGY_ERROR` line.
- Hooks like Claude Code's: `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
  `Stop`; JSON input has `hookEventName`, `cwd`, `toolCall.id`, `continuation_active`.
  Where the hook config lives (settings.json path) still to confirm.
- OSC 7501 terminal status (working / waiting for input / done / failed) and OSC 9;4 progress:
  a fallback status source that needs no hooks.
- `agy usage --json`: account quota. `agy conversations list`.
- Not signed in on this Mac yet: `usage`/`models` say "Please sign in". The owner signs in by
  running `agy` once (Google account). Usage JSON shape unknown until then.

## Plan
1. **Session kind `antigravity`** (`SessionKind`): the terminal runs `agy` in the project folder;
   resume with `agy --conversation <id>` (id from hooks or `conversations list`). Status from hooks
   (same hook bridge as Claude, `CLAUDEDECK_TERMINAL_ID`), OSC 7501 as fallback. Sidebar icon,
   New Session menu (Mac + phone), `claudedeck new <project> --agent antigravity [--prompt]`.
2. **Sub-agents both ways**
   - Claude → Antigravity: `claudedeck new … --agent antigravity --prompt - [--queue]` (a visible
     session) and `claudedeck agy run [--cwd DIR] [--model M] --prompt -` (headless `agy -p
     --output-format json`, prints only the result). A `~/.claude/skills/antigravity-subagent`
     skill says when and how.
   - Antigravity → Claude: the same `claudedeck` CLI is on PATH in agy sessions, plus a
     GEMINI.md/skill note for agy (`~/.gemini/GEMINI.md`).
3. **Limits**: poll `agy usage --json` (every 10 min and on demand) → shown next to the Claude
   accounts' usage (Mac Usage view, phone), `claudedeck account list` adds an Antigravity line;
   the scheduler may prefer agy when Claude accounts are limited (later).
4. Tests: kind round-trip in deck.json (old apps ignore unknown kind? check decoding fallback),
   hook mapping, usage parser with a fixture once the real JSON is known.

## Order
Kind + terminal + status (1) → CLI new/run + skill (2) → usage (3, after the owner signs in).
Effort: ~2 days.

## Update 2026-12-15 (owner signed in; Google AI Ultra)
- `agy usage --json`: `command.data.groups[]` (`Gemini Models`, `Claude and GPT models`), each with
  `buckets[]` {`id` (gemini-weekly, gemini-5h, 3p-weekly, 3p-5h), `name`, `window` (weekly|5h),
  `remaining_fraction` (0…1, absent when unknown), `reset_time` (ISO, absent when unused)}.
- `agy models`: gemini-4-neon/carbon/hydrogen (low…xhigh), orchestrators, claude-opus/sonnet-5-5.
- Owner: Antigravity takes what Claude can't do: image/video generation, image/video/audio
  analysis. The binary has `generate_image` / image_generation and transcription; Veo traces.
  Step 2 verifies each with a headless `agy -p` run and the sub-agent skill routes media work to it.
- Step 1 design (built): an agy session is a `.shell` session with `DeckSession.agent = antigravity`
  (older versions read a plain terminal), Program Status forced on, `AGY_CLI_OSC7501=on`, the
  shell types `agy …` (first prompt via `-i "$(cat file; rm -f file)"`), restart = `--continue`
  unless another agy terminal runs in the same folder. `claudedeck new --agent antigravity`.
  `wait` uses `SessionCLI.agentProgress` (agy's own status). Demo: `CLAUDEDECK_AGY_PATH` → tools/demo-agy.sh.
