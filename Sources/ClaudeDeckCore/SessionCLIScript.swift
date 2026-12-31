import Foundation

extension SessionCLI {
    /// `<Application Support>/ClaudeDeck/bin/claudedeck`, written on launch while the setting is
    /// on. Like `claudedeck-ask` it holds no secret: the token is in the session's environment.
    /// A script and not a binary: nothing to sign or bundle, and it always matches the running app;
    /// the rules live in the API (SessionCLI).
    public static let script = #"""
    #!/bin/sh
    # claudedeck: ClaudeDeck from inside the terminals it starts. `claudedeck help` for usage.
    # Exit codes: 0 ok/finished, 1 failed or error, 2 usage, 3 blocked, 4 refused, 5 unknown id,
    # 6 limited (wait: the session waits for its usage limit to reset), 7 unconfirmed (send: typed
    # but not seen taken), 8 unauthorized (the token isn't known: its session was removed),
    # 75 an owner approval is pending (server --no-wait, approval wait --timeout), 124 timeout
    # (docs/agents.md in the ClaudeDeck repository).

    usage() {
      cat <<'EOF'
    claudedeck: work with ClaudeDeck from the session (or terminal) it started.

      claudedeck list [--json]
          Sessions and terminals, with their state; "self" is this one, "mine" ones it opened.
      claudedeck open [--split right|left|down|none] [--cwd DIR] [--name NAME] [--json] [--] [COMMAND...]
          A plain terminal next to this session running COMMAND; prints its id.
          One argument is a shell command line ("npm run dev"); several are run as given.
      claudedeck send ID TEXT [--enter|--no-enter] [--json]
      claudedeck send ID --fresh [--queue] TEXT [--json]
          Types TEXT (- reads stdin) into a terminal this session opened or one beside it.
          ID "parent" is the session that started this one: an Antigravity or Codex terminal
          answers the Claude session that handed it the task (typed in, marked [its name]).
          --fresh: a new task gets a new session instead (small context): starts a Claude
          session in ID's project with ID's options and TEXT as its first prompt, after a line
          telling it to report back to this session; prints the new id (as new does).
          A Claude session gets it submitted (queued if it's working; --no-enter only types it);
          a plain terminal only with --enter. Another Claude session gets it as a note unless
          the user lets sessions type into Claude (a shared project's sessions always take it,
          and one a session stopped resumes for it: see project set). A Claude session's
          transcript is checked for the text (up to 12 s): while ClaudeDeck compacts it, or when
          it didn't take the text, it waits in ClaudeDeck's queue ("queued for", exit 0, don't
          resend); exit 7 when it isn't seen and may be lost.
      claudedeck capture ID [--lines N] [--trim] [--json]
          The screen and scrollback as text.
      claudedeck wait ID [--timeout SECONDS] [--json]
          Until the terminal's command finishes, or a Claude session is idle or needs the user.
          ID may be a queue id (new --queue): it waits for the start, then for the session.
          A Claude session at its usage limit: 6 while it waits for the reset; one moving to
          another account (Settings > Accounts) keeps running, so wait keeps waiting.
      claudedeck wait --all|--any ID... [--timeout SECONDS] [--json]
          --all: until every one stopped running (3 if any needs the user, else 1 if any
          failed, else 0). --any: until the first one does, with its code.
      claudedeck close ID|self [--force] [--remove|--keep] [--json]
          Ends this session or one it started, like End Session, and closes its pane. An idle
          Claude gets /exit (up to 15 s); --force ends the process when Claude is busy, blocked
          or doesn't leave. "self" ends after the current turn (--force: right away).
          --remove also removes it from the list (its Claude transcript is kept); --keep leaves
          it in the sidebar to be resumed. Without either, the user's setting decides (on by
          default: removed). Needs "Sessions may close sessions they started". Either way
          claudedeck resume ID brings it back (a removed one for 30 days).
      claudedeck remove ID [--json]
          Removes a session this one started that has already stopped from the list (the
          transcript is kept). A running one: close it (close --remove).
      claudedeck restart ID [--json]
          Stops the terminal's process and re-runs its command in the same pane, like the user's
          Restart Terminal (a stopped one is just started). Terminals this session opened, and,
          with "Sessions may restart command terminals in their own project", the terminals with
          a startup command in this session's project (also for send). Never other projects.
      claudedeck compact [ID|self] [--json]
          Types /compact into this session (the default: once the current turn is over) or a
          Claude session it started (now when idle, after its turn when it's working; 3 when it
          waits on a permission or a question). When your context runs low: update
          docs/HANDOFF.md first, then compact yourself.
      claudedeck remote-control off ID|self|--all [--no-wait] [--json]
          Asks the owner to turn Claude Code's Remote Control off in a Claude session (or in
          every one that has it on): a card in ClaudeDeck's Approvals (exit 75 while it waits;
          this command follows it unless --no-wait). Once approved, ClaudeDeck types
          /remote-control and picks "Disconnect this session" in each one after its turn.
          Nothing happens without the owner's yes.
      claudedeck notify TEXT
          A notification for the user.
      claudedeck ask [--agent NAME] QUESTION
          A question for the user, as a note beside this session (or for an agent you may ask).
      claudedeck status ID [--json]
          A session's state, who started it, the stall watch and the simulators it holds.
      claudedeck usage [--project ID|NAME|PATH] [--json]
          Each project's share of the plan's 5-hour and weekly usage (tokens, estimated cost).
      claudedeck skill setup [--user|--project] [--force]
          Installs the Claude Code skill that explains this command.

    Claude accounts (Settings > Accounts):
      claudedeck account list [--json]
          Every account: priority, 5-hour and weekly usage, limited / near its limit, reset,
          sessions; "active" is where new sessions start, "current" is this session's. Then the
          sessions not on the account they belong on (moved off it at a limit) and why they stay.
      claudedeck account current [--json]
          This session's account.
      claudedeck account switch [--to NAME] [--json]
          Moves this session to another account (default: the first with room): it ends and
          resumes the same conversation there a moment after this prints. Nothing else to do.
      claudedeck account remove NAME [--json]
          Removes an account (its plan ended): idle sessions on it move to the default account
          first, the same conversation resumes there; refused while one works or waits on a
          prompt. Its folder goes to the Trash; the login stays in the Keychain.
      claudedeck account reserve [--json]
          The main account (the Chrome browsers are tied to it), its reserve percent and the
          reserved projects that always run on it (default: default account, 90%, AppFactory).
      claudedeck account reserve [--main NAME] [--at PERCENT|off] [--projects A,B] [--json]
          Sets them (values not given are kept). Past the reserve (5-hour or weekly window)
          every other session leaves the main account at its next message and new sessions
          start elsewhere; when no other account has room nothing moves.

    Decisions for the owner (don't wait: the answer comes later as a message). Write them in Turkish:
      claudedeck decide QUESTION [--options "A,B,C"] [--recommend A] [--context TEXT] [--project P]
                        [--supersedes ID] [--json]
          Asks the owner and returns at once with the decision's id (d_...). Keep working.
          --context - reads stdin. --project: id, name or path (default: this session's).
          --supersedes ID cancels that pending one and asks this instead (both or neither).
          The same question already waiting from this session: prints its id, nothing new.
      claudedeck decision get ID [--json]
          pending, answered: ANSWER, or cancelled: REASON.
      claudedeck decision cancel ID [--reason TEXT] [--json]
          Withdraws a pending decision this session (or one it started) asked.
      claudedeck approval status ID [--json]   (a_…: pending with the time left, approved → result, refused, expired)
      claudedeck approval wait ID [--timeout S] [--json]
          Waits for an approval a server command asked for and prints that command's own answer
          (and exits with its code); 75 when --timeout ran out first.
      claudedeck approval cancel ID [--json]   (withdraws one this session asked for)
      claudedeck decisions [--pending] [--json]
          Every decision, newest first.
    \#(inboxUsage)
    \#(portfolioUsage)
    Simulators (Settings > Agents: "Sessions may reserve simulators"):
      claudedeck sim acquire [--device "iPhone 17 Pro"] [--duo] [--json]
          Simulators of this session's own, booted: prints "UDID  NAME" per device. --duo alone is
          an iPhone Duo; with --device it adds an iPhone Duo to that device. No other session gets them until they're released.
          Slimmed with simslim when installed (Settings > Simulators): only store,icloud stay on, plus the
          project's simslim.json "except" list. [--keep|--keep-cat family,health] keeps more categories,
          [--full-slim|--plain] keeps none (pixel checks), [--stock] skips simslim, [--keep-state] never
          reboots a booted device to slim it, [--project P] reads P's simslim.json. --json adds slim
          ("on", "off", "unavailable"), slim_profile and memory_bytes.
      claudedeck sim release [UDID] [--unslim] [--json]
          Releases one (or, without UDID, all of this session's). Also when the session ends. The slim
          overrides stay (the next acquire is fast); --unslim restores the device to stock.
      claudedeck sim list [--json]
          The held simulators (and their holders) and ClaudeDeck's free ones.
      claudedeck sim prune [--dry-run] [--older-than 3d] [--json]
          Deletes ClaudeDeck's own pool simulators that are shut down, held by nobody and unused for
          --older-than (default: Settings > Resources, 3 days), plus the oldest ones past the booted
          cap + 2 per device type. Prints what was (--dry-run: would be) deleted. Booted, held and
          your own simulators are never deleted. ClaudeDeck also prunes at launch and once a day.
          While the Mac is overloaded, or with too many simulators booted (Settings > Resources),
          acquire is refused: overloaded / too_many_booted (exit 4). Release what you're done with.

    The Mac's load and build slots (Settings > Resources):
      claudedeck load [--json] [--detail]
          ok, busy or overloaded, with the load, memory, booted simulators, running builds,
          Claude sessions, who holds the build slots and which overload trigger fired. --detail
          adds CPU and memory per session (with its child processes) and per project. Busy holds
          nothing back; only overloaded does. Check it before heavy work.
      claudedeck heavy [--wait SECONDS] [--label TEXT] -- COMMAND...
          Waits for a build slot (default up to 3600 s), runs COMMAND, releases the slot and
          exits with COMMAND's code. Wrap xcodebuild, swift build, gradle, npm run build in it.
          No slot in time: 124. Outside ClaudeDeck (or with the tool off) it just runs COMMAND.
      claudedeck slot acquire build [--wait SECONDS] [--label TEXT] [--json]
          Takes a build slot (prints its id, b_...); --wait waits in line for one (124: none in time).
      claudedeck slot release build [SLOT_ID] [--json]
          Gives it back (without SLOT_ID: every slot this session holds). Slots also go back when
          the session ends, or after the longest hold (Settings > Resources, 60 min).

    Projects and sessions (Settings > Agents: "Sessions may add projects and start Claude sessions"):
      claudedeck projects [--json]
          The deck's projects: id, sessions, group, name ("(shared)" after a shared one), path.
      claudedeck project add PATH [--name NAME] [--group GROUP] [--create] [--json]
          Adds a folder as a project (an existing one: returns it). --create makes the folder,
          only under your home folder. Prints the project id.
    \#(projectStatusUsage)
    \#(projectSharedUsage)
      claudedeck project rename PROJECT NEWNAME [--folder] [--json]
          Renames a project, like its Rename… in ClaudeDeck; --folder also renames its folder
          (next to where it is), moves Claude's conversations of it, repairs git worktrees and
          moves ServerPlan's stored paths under it (when ServerPlan supports it). Only from a
          session of a coordinator project (the owner marks one in the project's menu), and only
          while no session or terminal of PROJECT runs (409 sessions_running lists them).
      claudedeck new [--project ID|NAME|PATH] [--name NAME] [--prompt TEXT] [--worktree NAME]
                     [--permission-mode MODE] [--allow RULE]... [--model MODEL] [--effort LEVEL]
                     [--add-dir DIR]... [--skill NAME] [--account NAME|auto] [--queue] [--json]
          Starts a Claude session (in this session's project by default) and types TEXT once
          Claude is up. Prints the session id; wait, capture and send work on it.
          MODE: default, acceptEdits, plan, auto, dontAsk, manual, bypassPermissions (needs its
          own setting, as does a rule allowing every shell command: Bash, "Bash(*)"). RULE: a tool rule for claude --allowedTools ("Bash(git *)", Edit).
          LEVEL: low, medium, high, xhigh, max. --skill starts with /NAME (TEXT as its arguments).
          --queue: over the cap or rate limit, or while the Mac is overloaded, waits in a queue
          instead; prints a queue id (q_...). Without it an overloaded Mac refuses: overloaded.
          --account: the Claude account (account list); auto: the first with room. Default: the
          project's pinned account, else the one new sessions use.
          --agent antigravity: an Antigravity CLI (agy) terminal instead of Claude, with TEXT as
          its first prompt; --model, --effort and --permission-mode (acceptEdits, plan, auto,
          bypassPermissions) go to agy. wait, capture and send work on it; its status is agy's own.
          --agent codex (or gpt): an OpenAI Codex CLI terminal (the ChatGPT account), the same way;
          its status comes from Codex's title (working while its spinner runs).
      claudedeck agy run --prompt TEXT|- [--cwd DIR] [--model M] [--effort L] [--mode MODE] [--timeout S] [--json]
          Runs one Antigravity (agy -p) task here, without a session, and prints its answer.
          For what Claude can't do: image or video generation, image/video/audio analysis.
          --mode: default auto (headless agy refuses tools that would ask). --timeout: seconds
          (default 600; exit 3 when it runs out). agy usage | agy models: its quota and models.
      claudedeck codex run --prompt TEXT|- [--cwd DIR] [--model M] [--effort L] [--mode MODE] [--timeout S]
          Runs one Codex (codex exec) task here, without a session, and prints its answer.
          --mode: auto (default, may edit the folder), plan (read-only). codex status: sign-in state.
          Refused (exit 4) when Antigravity or Codex is turned off in Settings > Coding Agents.
      claudedeck preset show [PROJECT] [--json]
      claudedeck preset set PROJECT [--permission-mode MODE] [--allow RULE]... [--model MODEL] [--effort LEVEL]
                     [--add-dir DIR]... [--compact-at TOKENS|off] [--mcp-only NAME,...|off]
      claudedeck preset clear PROJECT
          Options new uses in PROJECT when it isn't given them (a flag replaces that field).
          set keeps what it isn't given (launch options as a whole); clear removes everything.
          --compact-at: live auto-compact for the project's running sessions once their context
          passes TOKENS (90k, 120000; off: never). Default: Settings (120K), 90K for standing
          agents (ReleaseGate, DesignGate, IdeaScout, ASO, ServerPlan, claudeDeck, AppFactory).
          --mcp-only: the project's Claude sessions load only these MCP servers (from Claude
          Code's config; pencil: Settings > Pencil) and no claude.ai connectors, from their next
          start or resume; off: the usual servers again.
          --add-dir: a folder passed as claude --add-dir (read and upload from it, e.g. Chrome
          file_upload of a key under ~/Desktop/ProjectDetail/...). A preset's folders apply to
          every start and resume of the project's sessions, also ones started before.
      claudedeck model replace FROM TO [--json]
          Moves every preset and session pinned to model FROM (claude-opus-5-5, also with a
          [1m] suffix) to TO, removed sessions included. Running sessions switch on their next
          start or resume.
      claudedeck queue list [--json] | queue show QID [--json] | queue cancel QID
          Queued starts; show prints the session id once it started.
      claudedeck resume ID [--prompt TEXT|-] [--queue] [--json]
          Resumes a stopped Claude session this one started (or one they started, or any
          session of a shared project the owner didn't stop) with its
          conversation and the same id, so send, wait and decide answers reach it again. One
          removed from the list comes back for 30 days while its transcript exists. --prompt is
          its first message. Counts like new (cap, rate limit, load); --queue waits for room.

    ServerPlan (Settings > Agents: "Sessions may use ServerPlan"):
      claudedeck server list | projects | dirs | features | cloudflare | deployments [--project P]
      claudedeck server health|containers|ports SERVER
      claudedeck server logs SERVER CONTAINER [--tail N] [--follow] [--grep TEXT] [--since 10m|TIME] [--until 5m|TIME] [--timestamps]
      claudedeck server logs SERVER CONTAINER --saved [--file F] [--tail N]   (the log files ServerPlan saved: without --file the list)
      claudedeck server deploy PROJECT [--server S] [--force] [--wait]
      claudedeck server deploy-status DEPLOYMENT [--wait]
      claudedeck server container SERVER CONTAINER start|stop|restart   (no card; logged)
      claudedeck server container SERVER CONTAINER status|inspect|env|stats|logs [--tail N] [--follow] [--grep TEXT]
      claudedeck server container SERVER CONTAINER recreate|pull|remove   (remove: the owner confirms; newer panels)
      claudedeck server stats SERVER | disk SERVER   (CPU, memory, disk; per container and docker's disk on newer panels)
      claudedeck server prune SERVER [--images dangling|unused|none] [--volumes] [--no-build-cache] [--no-containers]   (the owner confirms)
      claudedeck server ratelimit show HOST | ratelimit clear HOST   (Cloudflare rate limiting; clear: the owner confirms)
      claudedeck server ratelimit set HOST [--paths /init,/v1/*] [--rate 20/10s]   (replacing the zone's rule: no card; logged)
      claudedeck server scan DIR-ID|PATH
      claudedeck server project show PROJECT
      claudedeck server project set PROJECT [--server S] [--port N] [--volume PATH] [--dockerfile PATH]
      claudedeck server env get PROJECT
      claudedeck server env set PROJECT [--from-file FILE | -] [--secret KEY]... [KEY=VALUE...]
      claudedeck server dockerfile template PROJECT | dockerfile write PROJECT (--from-file FILE | -) [--port N]
      claudedeck server db create PROJECT
      claudedeck server domain list [--server S]
      claudedeck server domain check DOMAIN      (available? the price, renewal, premium, whether an agent may buy it)
      claudedeck server domain buy DOMAIN --approval DECISION_ID [--years 1|2] [--no-dns]
      claudedeck server domain renew DOMAIN --approval DECISION_ID [--yes]   (one of ours, 1 year; without --yes the free quote)
          Spends money (the Namecheap balance). DECISION_ID: a claudedeck decide the owner answered
          that names DOMAIN; then the owner confirms the price in ClaudeDeck.
      claudedeck server balance [--refresh]   (the Namecheap balance: available, account, threshold, LOW; --refresh asks Namecheap now)
      claudedeck server domain add PROJECT SUBDOMAIN BASE [--server S] [--port N] [--websocket] [--target T]
      claudedeck server domain add --static SERVER SUBDOMAIN BASE [--target /opt/static/DIR] [--no-clean-urls]
      claudedeck server static add SERVER BASE      (the root static site of BASE)
      claudedeck server sync DOMAIN FOLDER          (upload a static site's files)
      claudedeck server paths relocate OLD_PREFIX NEW_PREFIX [--dry-run]   (ServerPlan's stored local paths
          under OLD_PREFIX, on whole path components, move to NEW_PREFIX; ids stay. --dry-run lists them;
          a real run goes ahead, logged. project rename --folder does this by itself)
      claudedeck server dns sync DOMAIN | zone add NAME | ns set DOMAIN
      claudedeck server env rescan PROJECT [--dry-run]   (new keys from .env.example)
      claudedeck server env rm PROJECT ENV_ID   (one row by its id from env get; the owner confirms)
      claudedeck server project rm PROJECT | domain rm DOMAIN | pg drop SERVER DB | image rm SERVER NAME:TAG
          Deletes for decommissioning (newer panels, admin token). Each one: the owner confirms in
          ClaudeDeck; one call, one approval. project rm: 409 while domains still link to it;
          image rm: 409 while a container uses the image.
      claudedeck server sql PROJECT QUERY|- [--local] [--write]   (--write: the owner confirms)
      claudedeck server local run PROJECT [--server S] [--port N] [--no-cache] [--wait]
      claudedeck server local status PROJECT [--wait] | local logs PROJECT [--tail N] | local stop PROJECT
      claudedeck server local-env get PROJECT | local-env set PROJECT [--from-file FILE | -] [KEY=VALUE...]
      claudedeck server local-env unset PROJECT KEY...
      claudedeck server db clone-for-local PROJECT [--server S] [--database DB] [--target NAME] [--wait]
      claudedeck server db clone-status JOB [--wait]
      claudedeck server git branches|pull|push PROJECT | git switch PROJECT BRANCH   (push, switch: no card; logged)
      claudedeck server refresh PROJECT | build PROJECT [--no-cache]
      claudedeck server pull-deploy PROJECT [--server S] [--force] [--wait]
      claudedeck server diagnose PROJECT | diagnose fix PROJECT ACTION   (fix: no card; logged)
      claudedeck server deploy-cancel DEPLOYMENT   (no card; logged)
      claudedeck server domain set DOMAIN [--server S] [--port N] [--target T] [--project P]
          [--[no-]websocket] [--[no-]clean-urls] [--[no-]ssl]   (replacing an A record: no card; logged)
      claudedeck server domain apply|nginx|purge DOMAIN
      claudedeck server cloudflare purge|ssl|ssl-full BASE
      claudedeck server pg databases|users SERVER | pg user-add SERVER USERNAME PROJECT
      claudedeck server pg grant SERVER USER DB [--revoke] | pg clone SERVER DB TARGET [--project P] [--wait]
      claudedeck server server-env get SERVER | server-env set SERVER [--from-file FILE | -] [KEY=VALUE...]
          SERVER, PROJECT: an id or a name. Not every panel has every command: see server features.
          A command the owner must approve (exit 4 if refused) waits for the answer, up to the
          owner's setting (24 hours by default): it prints "waiting for the owner to approve a_…" on
          stderr and long-polls. --no-wait prints "pending approval a_…" and exits 75 at once; ClaudeDeck
          runs the command itself once approved and queues the result for this session.

    ID: an id from `claudedeck list`, its first 8 characters, or "self".
    Exit codes: 0 ok/finished, 1 failed (or another error), 2 usage, 3 blocked (needs the user),
    4 refused, 5 unknown id, 6 limited (waits for its usage limit to reset), 7 unconfirmed (send
    --enter: typed, but the session's transcript doesn't show it taken), 8 unauthorized (this
    token isn't known to ClaudeDeck: its session was removed), 75 an owner approval
    is pending (server --no-wait, approval wait --timeout), 124 timeout.
    EOF
    }

    die() { printf 'claudedeck: %s\n' "$1" >&2; exit "${2:-2}"; }

    need_session() {
      if [ -z "${CLAUDEDECK_CLI_TOKEN:-}" ] || [ -z "${CLAUDEDECK_CLI_URL:-}" ]; then
        die "only works in a terminal ClaudeDeck started while Settings > Agents > Command-line tool for sessions was on." 2
      fi
    }

    fmt() { if [ "$json" = 1 ]; then echo json; else echo text; fi; }

    check_id() {
      [ -n "$1" ] || die "$2: which one? See claudedeck list."
      case "$1" in *[!A-Za-z0-9_-]*) die "$2: not an id: $1" ;; esac
    }

    # call PATH CURL-ARGS...: the answer's body in $body, its exit code in $code.
    call() {
      path=$1; shift
      # Connection refused (curl 7): ClaudeDeck is relaunching (an update), up to ~40 s; the
      # request never reached it, so sending it again is safe.
      tries=0
      while :; do
        out=$(curl -sS -m "${max_time:-40}" \
          -w '\n%{http_code} e=%header{x-claudedeck-exit} n=%header{x-claudedeck-next} m=%header{x-claudedeck-note}' \
          -H "Authorization: Bearer $CLAUDEDECK_CLI_TOKEN" "$@" "$CLAUDEDECK_CLI_URL$path" 2>&1) && break
        [ $? = 7 ] && [ "$tries" -lt "${CLAUDEDECK_CONNECT_RETRIES:-20}" ] || break
        tries=$((tries + 1)); sleep 2
      done
      status=$(printf '%s\n' "$out" | tail -n 1)
      body=$(printf '%s\n' "$out" | sed '$d')
      # "<http> e=<exit header> n=<next header> m=<note header>"; any header may be missing
      # (empty after its prefix, so the fields never shift).
      set -- $status
      http=${1:-000}; code=${2#e=}; next=${3#n=}; note=${4#m=}
      case "$http" in
        000)
          if [ "${soft:-0}" = 1 ]; then code=1; return 0; fi
          die "ClaudeDeck isn't answering. Is it running, with Settings > Agents > Local API on?" 1 ;;
      esac
      if [ -z "$code" ]; then
        case "$http" in
          404) [ "${soft:-0}" = 1 ] && { code=4; return 0; }
               die "the command-line tool is off in ClaudeDeck (Settings > Agents)." 4 ;;
          2??) code=0 ;;
          400|405) code=2 ;;
          401) code=8 ;;
          403|429) code=4 ;;
          *) code=1 ;;
        esac
      fi
    }

    # Prints the answer and exits with its code (errors go to stderr unless --json). A server
    # command waiting on the owner (exit 75) follows its approval first, unless --no-wait.
    finish() {
      if [ "$code" = 75 ] && [ "${follow_approval:-0}" = 1 ]; then
        follow_approval=0
        approval_follow
      fi
      case "$http" in
        2??) [ -n "$body" ] && printf '%s\n' "$body" ;;
        *)
          if [ "$json" = 1 ]; then
            printf '%s\n' "$body"
          else
            reason=$(printf '%s' "$body" | sed -n 's/.*"error":"\([^"]*\)".*/\1/p')
            message=$(printf '%s' "$body" | sed -n 's/.*"message":"\([^"]*\)".*/\1/p')
            case "$reason" in
              setting_off) hint=" (not allowed in ClaudeDeck: Settings > Agents > Command-line tool)" ;;
              bad_age) hint=" (--older-than takes a positive age: 3d, 12h, 90m)" ;;
              too_many_starts|too_many_projects|too_many_running) hint=" (rate limit or cap; try later, or new --queue)" ;;
              too_many_queued) hint=" (the queue is full; try later)" ;;
              bypass_off) hint=" (bypassPermissions is off in ClaudeDeck: Settings > Agents > Command-line tool)" ;;
              bad_permission_mode) hint=" (default, acceptEdits, plan, auto, dontAsk, manual or bypassPermissions)" ;;
              bad_effort) hint=" (low, medium, high, xhigh or max)" ;;
              bad_allow) hint=" (a tool rule like Edit or \"Bash(git *)\")" ;;
              bad_add_dir) hint=" (an absolute folder or ~/..., at most 20)" ;;
              unknown_skill) hint=" (no such skill in ~/.claude/skills, the project's .claude/skills or a plugin)" ;;
              unknown_queue_id) hint=" (see claudedeck queue list)" ;;
              queued) hint=" (still queued; claudedeck wait QID)" ;;
              queue_cancelled|queue_failed) hint=" (see claudedeck queue show QID)" ;;
              unknown_project) hint=" (see claudedeck projects)" ;;
              not_coordinator) hint=" (only sessions of a coordinator project may do that; the owner turns that on in the project's menu)" ;;
              owner_stopped) hint=" (ask the owner instead of retrying)" ;;
              sessions_running) hint=" (end them first; nothing was changed)" ;;
              bad_name) hint=" (a folder name can't be empty, contain / or be . or ..)" ;;
              exists) hint=" (something with that name is already next to the folder)" ;;
              missing) hint=" (the project's folder isn't there)" ;;
              bad_prefix|same_prefix|nested_prefix) hint=" (two different absolute folders, neither inside the other)" ;;
              owner_refused) hint=" (the owner refused or didn't answer in ClaudeDeck)" ;;
              approval_expired) hint=" (the owner didn't answer in time)" ;;
              approval_cancelled) hint=" (it was withdrawn)" ;;
              unknown_approval) hint=" (no such approval; ids look like a_…)" ;;
              not_pending) hint=" (it isn't pending any more; see claudedeck approval status)" ;;
              serverplan_off) hint=" (ServerPlan isn't set up in ClaudeDeck)" ;;
              not_available) hint="" ;;
              not_allowed) hint=" (this session's token doesn't allow that)" ;;
              unauthorized) hint=" (ClaudeDeck doesn't know this token: its session was removed, or it is from before ClaudeDeck 0.6.111; start the script again from a session)" ;;
              not_yours) case "$command_name" in
                  close|remove) hint=" (only this session, the sessions it started and the terminals it opened)" ;;
                  resume) hint=" (only Claude sessions this session started, or ones they started, or ones of a shared project)" ;;
                  restart) hint=" (only terminals this session opened, or command terminals of its own project)" ;;
                  compact) hint=" (only this session and the Claude sessions it started)" ;;
                  decide|decision) hint=" (only the session that asked it, or one that started that session)" ;;
                  *) hint=" (only terminals this session opened, or ones beside it)" ;;
                esac ;;
              close_off) hint=" (not allowed in ClaudeDeck: Settings > Agents > \"Sessions may close sessions they started\")" ;;
              restart_off) hint=" (not allowed in ClaudeDeck: Settings > Agents > \"Sessions may restart command terminals in their own project\")" ;;
              cannot_restart_self) hint=" (a session can't restart itself)" ;;
              running) hint=" (it is running already; send or wait instead)" ;;
              not_resumable) hint=" (its conversation can't be resumed: no transcript, or its folder or project is gone)" ;;
              not_restarted) hint=" (ClaudeDeck couldn't stop it; try again)" ;;
              busy) hint=" (Claude is working; wait for it, or close --force)" ;;
              still_running) case "$command_name" in
                  remove) hint=" (it is still running; use claudedeck close ID --remove)" ;;
                  *) hint=" (Claude didn't leave after /exit; close --force ends it)" ;;
                esac ;;
              read_only) hint=" (it runs in another app's session helper)" ;;
              unknown_session) hint=" (see claudedeck list)" ;;
              ambiguous) hint=" (give more of the id)" ;;
              not_running) hint=" (it isn't running)" ;;
              not_claude) case "$command_name" in
                  remote-control) hint=" (only Claude sessions have Remote Control)" ;;
                  resume) hint=" (only Claude sessions can be resumed; restart is for terminals)" ;;
                  *) hint=" (only Claude sessions can be compacted)" ;;
                esac ;;
              blocked) hint=" (a permission or a question is on screen)" ;;
              bad_recommend) hint=" (--recommend must be one of --options, or its number)" ;;
              too_many_options) hint=" (at most 10 options)" ;;
              too_many_pending|too_many) hint=" (too many questions waiting; wait for answers)" ;;
              unknown_decision) hint=" (see claudedeck decisions)" ;;
              already_answered) hint=" (the owner answered it already; see claudedeck decision get)" ;;
              already_cancelled) hint=" (it was cancelled already)" ;;
              unknown_message) hint=" (see claudedeck inbox list)" ;;
              unknown_wait) hint=" (see claudedeck app wait list)" ;;
              bad_stage|bad_downloads|bad_party|bad_since|nothing_to_set) hint="" ;;
              bad_ref) hint=" (--ref takes a decision d_... or a message m_... id)" ;;
              too_long) case "$command_name" in
                  inbox) hint=" (--title at most 200 characters, --body at most 64 KB)" ;;
                  app|apps) hint="" ;;
                  *) hint="" ;;
                esac ;;
              unknown_account) hint=" (see claudedeck account list)" ;;
              no_account) hint=" (no other account has room; see claudedeck account list)" ;;
              account_limited) hint=" (that account is at its usage limit)" ;;
              not_logged_in) hint=" (nobody is logged in on that account: Settings > Accounts)" ;;
              pinned) hint=" (this session or its project is pinned to its account, or its project is reserved for the main account)" ;;
              bad_percent) hint=" (--at is a percent 0-100 or off)" ;;
              same_account) hint=" (already on that account)" ;;
              in_use) hint=" (these sessions work or wait on a prompt on it; try again once they are idle)" ;;
              default_account) hint=" (the default account can't be removed)" ;;
              switching) hint=" (already moving)" ;;
              switching_account) hint=" (it is being moved to another account; try again in a moment)" ;;
              too_many_simulators) hint=" (at most 4 per session; release some first)" ;;
              overloaded) case "$command_name" in
                  new) hint=" (the Mac is overloaded: try later, or new --queue to start once it no longer is; see claudedeck load)" ;;
                  *) hint=" (the Mac is overloaded: try later and release simulators you're done with; see claudedeck load)" ;;
                esac ;;
              busy) case "$command_name" in
                  new) hint=" (the Mac is busy, so new work waits: try later, or new --queue to start once it isn't; see claudedeck load)" ;;
                  sim) hint=" (the Mac is busy, so new simulators wait: try later; see claudedeck load)" ;;
                  *) hint="" ;;
                esac ;;
              too_many_booted) hint=" (too many simulators are booted: release yours, or try later; see claudedeck load)" ;;
              no_slot) hint=" (every build slot is taken; slot acquire --wait SECONDS, or see claudedeck load)" ;;
              unknown_slot) hint=" (the only kind is build)" ;;
              unknown_slot_id) hint=" (this session holds no such slot; see claudedeck load)" ;;
              unknown_device) hint=" (no such simulator device type; see xcrun simctl list devicetypes)" ;;
              no_runtime) hint=" (no installed runtime runs that device type)" ;;
              not_held) hint=" (no session holds that simulator)" ;;
              simctl_failed) hint="" ;;
              *) hint="" ;;
            esac
            printf 'claudedeck: %s%s%s (HTTP %s)\n' "${reason:-$body}" "${message:+: $message}" "$hint" "$http" >&2
          fi
          ;;
      esac
      exit "$code"
    }

    # The approval a server call's "pending" answer names: waits for it unless --no-wait.
    approval_follow() {
      aid=$(printf '%s' "$body" | sed -n -e 's/.*"id" *: *"\(a_[A-Za-z0-9]*\)".*/\1/p' -e 's/^pending approval \(a_[A-Za-z0-9]*\).*/\1/p' | head -n 1)
      [ -n "$aid" ] || return 0
      if [ "${no_wait:-0}" = 1 ]; then
        if [ "$json" = 1 ]; then printf '%s\n' "$body"; else printf 'pending approval %s\n' "$aid"; fi
        exit 75
      fi
      printf 'claudedeck: waiting for the owner to approve %s in ClaudeDeck (claudedeck approval cancel %s withdraws it)\n' \
        "$aid" "$aid" >&2
      approval_poll "$aid" 0
    }

    # approval_poll ID TIMEOUT: long-polls until the call behind the approval answered (its own
    # status, body and exit code), or TIMEOUT seconds passed (0: no limit; then exit 75). Retries
    # ClaudeDeck not answering for up to 10 minutes; a 401 after a restart ends it with exit 75.
    approval_poll() {
      p_id=$1; p_limit=$2; p_start=$(date +%s); p_misses=0
      while :; do
        p_window=25
        if [ "$p_limit" -gt 0 ]; then
          p_left=$((p_limit - ($(date +%s) - p_start)))
          [ "$p_left" -lt 0 ] && p_left=0
          [ "$p_left" -lt "$p_window" ] && p_window=$p_left
        fi
        max_time=$((p_window + 15)); soft=1
        call "/approvals/$p_id/wait" -G --data-urlencode "timeout=$p_window" --data-urlencode "format=$(fmt)"
        soft=0
        if [ "$http" = 000 ]; then
          p_misses=$((p_misses + 1))
          [ "$p_misses" -gt 60 ] && die "ClaudeDeck isn't answering. Is it running, with Settings > Agents > Local API on?" 1
          if [ "$p_limit" -gt 0 ] && [ $((p_limit - ($(date +%s) - p_start))) -le 0 ]; then code=75; return 0; fi
          sleep 10
          continue
        fi
        p_misses=0
        if [ "$http" = 401 ]; then
          # ClaudeDeck restarted and this terminal's token went with it: the approval is kept,
          # and its result is queued for the session once it's answered.
          printf 'claudedeck: ClaudeDeck restarted; %s stays pending and its result will be queued for this session (claudedeck approval status %s in a new terminal)\n' \
            "$p_id" "$p_id" >&2
          http=202; body=""; code=75
          return 0
        fi
        [ "$code" = 75 ] || return 0
        if [ "$p_limit" -gt 0 ] && [ $((p_limit - ($(date +%s) - p_start))) -le 0 ]; then return 0; fi
      done
    }

    cmd_approval() {
      sub=${1:-}
      case "$sub" in
        status|wait|cancel) shift ;;
        *) die "approval: try claudedeck approval status ID, approval wait ID [--timeout S] or approval cancel ID" ;;
      esac
      id=""; timeout=0
      while [ $# -gt 0 ]; do
        case "$sub:$1" in
          *:--json) json=1 ;;
          wait:--timeout) [ $# -ge 2 ] || die "approval wait: --timeout needs seconds"; timeout=$2; shift ;;
          wait:--timeout=*) timeout=${1#*=} ;;
          *:-*) die "approval $sub: unknown option $1" ;;
          *) [ -z "$id" ] || die "approval $sub: one ID only"; id=$1 ;;
        esac
        shift
      done
      case "$id" in
        a_*) case "${id#a_}" in ""|*[!A-Za-z0-9]*) die "approval $sub: not an approval id (a_…): $id" ;; esac ;;
        *) die "approval $sub: not an approval id (a_…): ${id:-none given}" ;;
      esac
      case "$timeout" in ""|*[!0-9]*) die "approval wait: --timeout needs whole seconds (0: no limit)" ;; esac
      need_session
      case "$sub" in
        status) call "/approvals/$id" -G --data-urlencode "format=$(fmt)" ;;
        cancel) call "/approvals/$id/cancel" --data-urlencode "format=$(fmt)" ;;
        wait) approval_poll "$id" "$timeout" ;;
      esac
      finish
    }

    # An argument as a shell reads it back: bare when it's plain, else in single quotes.
    quote() {
      case "$1" in
        ""|*[!A-Za-z0-9_./:=@%+,-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
        *) printf '%s' "$1" ;;
      esac
    }

    cmd_list() {
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          *) die "list: unknown option $1" ;;
        esac
        shift
      done
      need_session
      call /sessions -G --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_open() {
      split=right; cwd=""; name=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --split) [ $# -ge 2 ] || die "open: --split needs right, left, down or none"; split=$2; shift ;;
          --split=*) split=${1#*=} ;;
          --cwd) [ $# -ge 2 ] || die "open: --cwd needs a folder"; cwd=$2; shift ;;
          --cwd=*) cwd=${1#*=} ;;
          --name) [ $# -ge 2 ] || die "open: --name needs a name"; name=$2; shift ;;
          --name=*) name=${1#*=} ;;
          --json) json=1 ;;
          --) shift; break ;;
          -*) die "open: unknown option $1" ;;
          *) break ;;
        esac
        shift
      done
      case "$split" in right|left|down|none) ;; *) die "open: --split is right, left, down or none" ;; esac
      if [ -n "$cwd" ]; then
        [ -d "$cwd" ] || die "open: no such folder: $cwd"
        cwd=$(cd "$cwd" && pwd -P)
      fi
      if [ $# -eq 1 ]; then
        command=$1
      else
        command=""
        for arg in "$@"; do command="$command${command:+ }$(quote "$arg")"; done
      fi
      need_session
      call /terminals --data-urlencode "command=$command" --data-urlencode "cwd=$cwd" --data-urlencode "name=$name" \
        --data-urlencode "split=$split" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_send() {
      enter=""; id=""; text=""; have_text=0; options=1; fresh=0; queue=0
      while [ $# -gt 0 ]; do
        case "$options:$1" in
          1:--fresh) fresh=1 ;;
          1:--queue) queue=1 ;;
          1:--enter) enter=1 ;;
          1:--no-enter) enter=0 ;;
          1:--json) json=1 ;;
          1:--) options=0 ;;
          1:-?*) die "send: unknown option $1 (use -- before text that starts with -)" ;;
          *)
            if [ -z "$id" ]; then id=$1
            elif [ "$have_text" = 0 ]; then text=$1; have_text=1
            else die "send: one TEXT only (quote it)"
            fi
            ;;
        esac
        shift
      done
      check_id "$id" send
      [ "$have_text" = 1 ] || [ "$enter" = 1 ] || die "send: nothing to send (TEXT, or --enter for Return)"
      [ "$text" = "-" ] && text=$(cat)
      need_session
      if [ "$fresh" = 1 ]; then
        # A new task: a new session in ID's project (ID's options), TEXT its first prompt.
        [ -n "$text" ] || die "send --fresh: needs TEXT (the task)"
        call "/projects/self/sessions" --data-urlencode "from=$id" --data-urlencode "prompt=$text" \
          --data-urlencode "queue=$queue" --data-urlencode "format=$(fmt)"
        finish
      fi
      call "/sessions/$id/send" --data-urlencode "text=$text" --data-urlencode "enter=$enter" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_capture() {
      id=""; lines=""; trim=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --lines) [ $# -ge 2 ] || die "capture: --lines needs a number"; lines=$2; shift ;;
          --lines=*) lines=${1#*=} ;;
          --trim) trim=1 ;;
          --json) json=1 ;;
          -*) die "capture: unknown option $1" ;;
          *) [ -z "$id" ] || die "capture: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_id "$id" capture
      case "$lines" in ""|*[!0-9]*) [ -z "$lines" ] || die "capture: --lines needs a number" ;; esac
      need_session
      call "/sessions/$id/screen" -G --data-urlencode "lines=$lines" --data-urlencode "trim=$trim" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_wait() {
      id=""; ids=""; mode=""; timeout=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --timeout) [ $# -ge 2 ] || die "wait: --timeout needs seconds"; timeout=$2; shift ;;
          --timeout=*) timeout=${1#*=} ;;
          --all|--any) [ -z "$mode" ] || [ "$mode" = "${1#--}" ] || die "wait: --all or --any, not both"; mode=${1#--} ;;
          --json) json=1 ;;
          -*) die "wait: unknown option $1" ;;
          *)
            check_id "$1" wait
            if [ -z "$id" ]; then id=$1; fi
            ids="$ids${ids:+,}$1"
            ;;
        esac
        shift
      done
      check_id "$id" wait
      [ -n "$mode" ] || [ "$id" = "$ids" ] || die "wait: one ID only (or --all / --any ID...)"
      case "$timeout" in ""|*[!0-9]*) die "wait: --timeout needs whole seconds (0: no limit)" ;; esac
      need_session
      start=$(date +%s)
      while :; do
        window=25
        if [ "$timeout" -gt 0 ]; then
          left=$((timeout - ($(date +%s) - start)))
          [ "$left" -lt 0 ] && left=0
          [ "$left" -lt "$window" ] && window=$left
        fi
        max_time=$((window + 15))
        if [ -n "$mode" ]; then
          call /wait -G --data-urlencode "ids=$ids" --data-urlencode "mode=$mode" --data-urlencode "timeout=$window" \
            --data-urlencode "format=$(fmt)"
        else
          call "/sessions/$id/wait" -G --data-urlencode "timeout=$window" --data-urlencode "format=$(fmt)"
        fi
        if [ "$code" = 124 ] && { [ "$timeout" -eq 0 ] || [ $((timeout - ($(date +%s) - start))) -gt 0 ]; }; then
          continue
        fi
        finish
      done
    }

    cmd_close() {
      id=""; force=0; remove=0; keep=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --force) force=1 ;;
          --remove) remove=1 ;;
          --keep) keep=1 ;;
          --json) json=1 ;;
          -*) die "close: unknown option $1" ;;
          *) [ -z "$id" ] || die "close: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_id "$id" close
      [ "$remove" = 1 ] && [ "$keep" = 1 ] && die "close: --remove or --keep, not both"
      need_session
      # Up to 15 s for Claude to leave after /exit, then the end of the process.
      max_time=60
      set -- --data-urlencode "force=$force"
      [ "$remove" = 1 ] && set -- "$@" --data-urlencode "remove=1"
      [ "$keep" = 1 ] && set -- "$@" --data-urlencode "keep=1"
      call "/sessions/$id/close" "$@" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_remove() {
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "remove: unknown option $1" ;;
          *) [ -z "$id" ] || die "remove: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_id "$id" remove
      need_session
      call "/sessions/$id/remove" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_restart() {
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "restart: unknown option $1" ;;
          *) [ -z "$id" ] || die "restart: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_id "$id" restart
      need_session
      # Up to ~10 s for the old process to go (SIGTERM, then SIGKILL).
      max_time=60
      call "/sessions/$id/restart" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_resume() {
      id=""; prompt=""; queue=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --prompt) [ $# -ge 2 ] || die "resume: --prompt needs text (- reads stdin)"; prompt=$2; shift ;;
          --prompt=*) prompt=${1#*=} ;;
          --queue) queue=1 ;;
          --json) json=1 ;;
          -*) die "resume: unknown option $1" ;;
          *) [ -z "$id" ] || die "resume: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_id "$id" resume
      [ "$id" = self ] && die "resume: a session can't resume itself (it is running)"
      [ "$prompt" = "-" ] && prompt=$(cat)
      need_session
      call "/sessions/$id/resume" --data-urlencode "prompt=$prompt" --data-urlencode "queue=$queue" \
        --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_compact() {
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "compact: unknown option $1" ;;
          *) [ -z "$id" ] || die "compact: one ID only"; id=$1 ;;
        esac
        shift
      done
      [ -n "$id" ] || id=self
      check_id "$id" compact
      need_session
      call "/sessions/$id/compact" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_remote_control() {
      sub=${1:-}
      case "$sub" in
        off) shift ;;
        *) die "remote-control: try claudedeck remote-control off ID|self|--all" ;;
      esac
      follow_approval=1
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          --no-wait) no_wait=1 ;;
          --all) [ -z "$id" ] || die "remote-control off: one ID, or --all"; id=all ;;
          -*) die "remote-control off: unknown option $1" ;;
          *) [ -z "$id" ] || die "remote-control off: one ID, or --all"; id=$1 ;;
        esac
        shift
      done
      [ -n "$id" ] || die "remote-control off: which session? An ID, self, or --all."
      check_id "$id" remote-control
      need_session
      call "/remote-control/off" --data-urlencode "target=$id" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_notify() {
      [ "${1:-}" = "--" ] && shift
      [ $# -gt 0 ] || die "notify: what should it say?"
      need_session
      call /notify --data-urlencode "text=$*"
      finish
    }

    cmd_ask() {
      agent=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --agent) [ $# -ge 2 ] || die "ask: --agent needs a name"; agent=$2; shift ;;
          --agent=*) agent=${1#*=} ;;
          --) shift; break ;;
          -*) die "ask: unknown option $1" ;;
          *) break ;;
        esac
        shift
      done
      [ $# -gt 0 ] || die "ask: what's the question?"
      need_session
      call /ask --data-urlencode "agent=$agent" --data-urlencode "question=$*"
      finish
    }

    # check_decision_id ID COMMAND: a d_ id, letters and digits only.
    check_decision_id() {
      [ -n "$1" ] || die "$2: which one? See claudedeck decisions."
      case "$1" in d_*) ;; *) die "$2: not a decision id: $1 (they start with d_)" ;; esac
      case "$1" in *[!A-Za-z0-9_]*) die "$2: not a decision id: $1" ;; esac
    }

    cmd_decide() {
      question=""; options=""; recommend=""; context=""; project=""; supersedes=""; have_q=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --options) [ $# -ge 2 ] || die "decide: --options needs \"A,B,C\""; options=$2; shift ;;
          --options=*) options=${1#*=} ;;
          --recommend) [ $# -ge 2 ] || die "decide: --recommend needs one of the options"; recommend=$2; shift ;;
          --recommend=*) recommend=${1#*=} ;;
          --context) [ $# -ge 2 ] || die "decide: --context needs text (- reads stdin)"; context=$2; shift ;;
          --context=*) context=${1#*=} ;;
          --project) [ $# -ge 2 ] || die "decide: --project needs an id, name or path"; project=$2; shift ;;
          --project=*) project=${1#*=} ;;
          --supersedes) [ $# -ge 2 ] || die "decide: --supersedes needs the id of the decision it replaces"; supersedes=$2; shift ;;
          --supersedes=*) supersedes=${1#*=} ;;
          --json) json=1 ;;
          --) shift
              if [ $# -gt 0 ]; then
                [ "$have_q" = 0 ] || die "decide: one QUESTION only (quote it)"
                question=$1; have_q=1; shift
              fi
              [ $# -eq 0 ] || die "decide: one QUESTION only (quote it)"
              break ;;
          -?*) die "decide: unknown option $1" ;;
          *) [ "$have_q" = 0 ] || die "decide: one QUESTION only (quote it)"; question=$1; have_q=1 ;;
        esac
        shift
      done
      [ -n "$question" ] || die "decide: what's the question?"
      [ -z "$supersedes" ] || check_decision_id "$supersedes" "decide --supersedes"
      [ "$context" = "-" ] && context=$(cat)
      case "$project" in
        /*|./*|../*) project=$(abs_path "$project") ;;
      esac
      need_session
      call /decisions --data-urlencode "question=$question" --data-urlencode "options=$options" \
        --data-urlencode "recommend=$recommend" --data-urlencode "context=$context" --data-urlencode "project=$project" \
        --data-urlencode "supersedes=$supersedes" --data-urlencode "format=$(fmt)"
      # Warnings that don't stop it (X-ClaudeDeck-Note: comma-separated codes).
      case "$http" in
        2??)
          case ",$note," in
            *,already_pending:*)
              existing=${note#*already_pending:}; existing=${existing%%,*}
              printf 'decide: already pending as %s\n' "$existing" >&2 ;;
          esac
          case ",$note," in
            *,not_turkish,*) printf '%s\n' "decide: owner-facing text should be Turkish (soru Türkçe olmalı)" >&2 ;;
          esac
          ;;
      esac
      finish
    }

    cmd_decision() {
      sub=${1:-}
      case "$sub" in
        get|cancel) shift ;;
        *) die "decision: try claudedeck decision get ID, or claudedeck decision cancel ID [--reason TEXT]" ;;
      esac
      id=""; reason=""
      while [ $# -gt 0 ]; do
        case "$sub:$1" in
          *:--json) json=1 ;;
          cancel:--reason) [ $# -ge 2 ] || die "decision cancel: --reason needs text"; reason=$2; shift ;;
          cancel:--reason=*) reason=${1#*=} ;;
          *:-*) die "decision $sub: unknown option $1" ;;
          *) [ -z "$id" ] || die "decision $sub: one ID only"; id=$1 ;;
        esac
        shift
      done
      check_decision_id "$id" "decision $sub"
      need_session
      if [ "$sub" = cancel ]; then
        call "/decisions/$id/cancel" --data-urlencode "reason=$reason" --data-urlencode "format=$(fmt)"
      else
        call "/decisions/$id" -G --data-urlencode "format=$(fmt)"
      fi
      finish
    }

    cmd_decisions() {
      pending=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --pending) pending=1 ;;
          --json) json=1 ;;
          *) die "decisions: unknown option $1" ;;
        esac
        shift
      done
      need_session
      call /decisions -G --data-urlencode "pending=$pending" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_projects() {
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          *) die "projects: unknown option $1" ;;
        esac
        shift
      done
      need_session
      call /projects -G --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_status() {
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "status: unknown option $1" ;;
          *) [ -z "$id" ] || die "status: one ID only"; id=$1 ;;
        esac
        shift
      done
      [ -n "$id" ] || id=self
      check_id "$id" status
      need_session
      call "/sessions/$id/status" -G --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_usage() {
      project=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --project) [ $# -ge 2 ] || die "usage: --project needs an id, name or path"; project=$2; shift ;;
          --project=*) project=${1#*=} ;;
          --json) json=1 ;;
          *) die "usage: unknown argument $1" ;;
        esac
        shift
      done
      case "$project" in ./*|../*) project=$(abs_path "$project") ;; esac
      need_session
      max_time=120
      call /usage -G --data-urlencode "project=$project" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_sim() {
      sub=${1:-}; [ $# -gt 0 ] && shift
      device=""; duo=0; udid=""; keep=""; full=0; stock=0; keep_state=0; unslim=0; project=""; dry_run=0; older_than=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --device) [ $# -ge 2 ] || die "sim: --device needs a device type (\"iPhone 17 Pro\")"; device=$2; shift ;;
          --device=*) device=${1#*=} ;;
          --duo) duo=1 ;;
          --keep|--keep-cat) [ $# -ge 2 ] || die "sim: $1 needs simslim categories (family,health)"; keep="${keep:+$keep,}$2"; shift ;;
          --keep=*|--keep-cat=*) keep="${keep:+$keep,}${1#*=}" ;;
          --full-slim|--plain) full=1 ;;
          --stock) stock=1 ;;
          --keep-state) keep_state=1 ;;
          --unslim) unslim=1 ;;
          --dry-run) dry_run=1 ;;
          --older-than) [ $# -ge 2 ] || die "sim prune: --older-than needs an age (3d, 12h)"; older_than=$2; shift ;;
          --older-than=*) older_than=${1#*=} ;;
          --project) [ $# -ge 2 ] || die "sim: --project needs a project"; project=$2; shift ;;
          --project=*) project=${1#*=} ;;
          --json) json=1 ;;
          -*) die "sim: unknown option $1" ;;
          *) [ -z "$udid" ] || die "sim: one UDID only"; udid=$1 ;;
        esac
        shift
      done
      case "$sub" in
        acquire)
          [ -z "$udid" ] || die "sim acquire: no UDID argument (options: --device, --duo, --keep, --full-slim, --stock, --keep-state, --project)"
          need_session
          # Creating, slimming and booting a simulator can take minutes (two with --device X --duo).
          max_time=1500
          case "$project" in ./*|../*) project=$(abs_path "$project") ;; esac
          call /sim/acquire --data-urlencode "device=$device" --data-urlencode "duo=$duo" --data-urlencode "keep=$keep" \
            --data-urlencode "full=$full" --data-urlencode "stock=$stock" --data-urlencode "keep_state=$keep_state" \
            --data-urlencode "project=$project" --data-urlencode "format=$(fmt)"
          # simslim warnings (X-ClaudeDeck-Note); the acquire itself went through.
          case "$http" in
            2??)
              old_ifs=$IFS; IFS=,
              for w in $note; do
                case "$w" in
                  slim_unavailable) printf '%s\n' "sim acquire: simslim isn't installed; the simulator runs stock (brew install mobai-app/tap/simslim)" >&2 ;;
                  slim_failed) printf '%s\n' "sim acquire: simslim failed; the simulator runs stock" >&2 ;;
                  slim_profile_invalid) printf '%s\n' "sim acquire: simslim.json isn't valid JSON; the default profile (store,icloud) is used" >&2 ;;
                  slim_unknown_category:*) printf '%s\n' "sim acquire: unknown simslim category ignored: ${w#slim_unknown_category:} (see simslim profiles)" >&2 ;;
                esac
              done
              IFS=$old_ifs ;;
          esac ;;
        release)
          case "$udid" in *[!A-Fa-f0-9-]*) die "sim release: not a UDID: $udid" ;; esac
          need_session
          call /sim/release --data-urlencode "udid=$udid" --data-urlencode "unslim=$unslim" --data-urlencode "format=$(fmt)" ;;
        list)
          need_session
          call /sim -G --data-urlencode "format=$(fmt)" ;;
        prune)
          [ -z "$udid" ] || die "sim prune: no UDID argument (options: --dry-run, --older-than AGE)"
          need_session
          max_time=900
          call /sim/prune --data-urlencode "dry_run=$dry_run" --data-urlencode "older_than=$older_than" --data-urlencode "format=$(fmt)" ;;
        *) die "sim: acquire, release, list or prune (claudedeck help)" ;;
      esac
      finish
    }

    cmd_load() {
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          --detail) detail=1 ;;
          *) die "load: unknown argument $1" ;;
        esac
        shift
      done
      need_session
      call /load -G --data-urlencode "format=$(fmt)" --data-urlencode "detail=${detail:-0}"
      finish
    }

    # slot_try KIND WAIT LABEL [TICKET]: asks for a slot, again and again until WAIT seconds have
    # passed (each ask waits up to 25 s on the app's side). The answer is in $http/$code/$body.
    slot_try() {
      s_kind=$1; s_wait=$2; s_label=$3; s_ticket=${4:-}
      s_start=$(date +%s)
      while :; do
        s_window=0
        if [ "$s_wait" -gt 0 ]; then
          s_left=$((s_wait - ($(date +%s) - s_start)))
          [ "$s_left" -lt 0 ] && s_left=0
          s_window=$s_left
          [ "$s_window" -gt 25 ] && s_window=25
        fi
        max_time=$((s_window + 15))
        call "/slot/$s_kind/acquire" --data-urlencode "ticket=$s_ticket" --data-urlencode "timeout=$s_window" \
          --data-urlencode "label=$s_label" --data-urlencode "format=$(fmt)"
        if [ "$code" = 124 ] && [ "$s_wait" -gt 0 ] && [ $((s_wait - ($(date +%s) - s_start))) -gt 0 ]; then
          continue
        fi
        return 0
      done
    }

    cmd_slot() {
      sub=${1:-}; [ $# -gt 0 ] && shift
      kind=""; slot=""; wait=0; label=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --wait) [ $# -ge 2 ] || die "slot: --wait needs seconds"; wait=$2; shift ;;
          --wait=*) wait=${1#*=} ;;
          --label) [ $# -ge 2 ] || die "slot: --label needs text"; label=$2; shift ;;
          --label=*) label=${1#*=} ;;
          --json) json=1 ;;
          -*) die "slot: unknown option $1" ;;
          *)
            if [ -z "$kind" ]; then kind=$1
            elif [ -z "$slot" ]; then slot=$1
            else die "slot: too many arguments"
            fi ;;
        esac
        shift
      done
      [ -n "$kind" ] || kind=build
      check_id "$kind" slot
      case "$wait" in ""|*[!0-9]*) die "slot: --wait needs whole seconds" ;; esac
      case "$sub" in
        acquire)
          [ -z "$slot" ] || die "slot acquire: no slot id here (slot acquire build [--wait SECONDS])"
          need_session
          ticket=""
          [ "$wait" -gt 0 ] && ticket="t$$-$(date +%s)"
          slot_try "$kind" "$wait" "$label" "$ticket" ;;
        release)
          [ -z "$slot" ] || check_id "$slot" slot
          need_session
          call "/slot/$kind/release" --data-urlencode "id=$slot" --data-urlencode "format=$(fmt)" ;;
        *) die "slot: acquire or release (claudedeck help)" ;;
      esac
      finish
    }

    # heavy: gives the slot (or the place in line) back, whatever ends the command.
    heavy_release() {
      if [ -n "${heavy_slot:-}" ]; then
        soft=1; json=0; max_time=10
        call /slot/build/release --data-urlencode "id=$heavy_slot" --data-urlencode "format=text"
      elif [ -n "${heavy_ticket:-}" ]; then
        soft=1; json=0; max_time=10
        call /slot/build/release --data-urlencode "ticket=$heavy_ticket" --data-urlencode "format=text"
      fi
      heavy_slot=""; heavy_ticket=""
    }

    cmd_heavy() {
      wait=3600; label=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --wait) [ $# -ge 2 ] || die "heavy: --wait needs seconds"; wait=$2; shift ;;
          --wait=*) wait=${1#*=} ;;
          --label) [ $# -ge 2 ] || die "heavy: --label needs text"; label=$2; shift ;;
          --label=*) label=${1#*=} ;;
          --) shift; break ;;
          -*) die "heavy: unknown option $1 (claudedeck heavy [--wait SECONDS] -- COMMAND...)" ;;
          *) break ;;
        esac
        shift
      done
      [ $# -gt 0 ] || die "heavy: which command? claudedeck heavy -- xcodebuild ..."
      case "$wait" in ""|*[!0-9]*) die "heavy: --wait needs whole seconds" ;; esac
      # Outside ClaudeDeck: nothing to wait for.
      if [ -z "${CLAUDEDECK_CLI_TOKEN:-}" ] || [ -z "${CLAUDEDECK_CLI_URL:-}" ]; then "$@"; exit $?; fi
      [ -n "$label" ] || label="$*"
      heavy_slot=""; heavy_ticket="t$$-$(date +%s)"
      trap 'heavy_release; exit 130' INT
      trap 'heavy_release; exit 143' TERM
      trap 'heavy_release; exit 129' HUP
      soft=1; json=0
      slot_try build "$wait" "$label" "$heavy_ticket"
      soft=0
      case "$http" in
        2??) heavy_slot=$body; heavy_ticket="" ;;
        400|405)
          # The acquire's answer is what's reported, not the release's.
          a_http=$http; a_body=$body; a_code=$code
          heavy_release
          http=$a_http; body=$a_body; code=$a_code; json=0
          finish ;;
        *)
          if [ "$code" = 124 ]; then
            heavy_release
            die "heavy: no build slot was free within $wait s; try again later (claudedeck load)" 124
          fi
          # ClaudeDeck not answering, the tool or the slots unavailable: run it anyway.
          printf 'claudedeck heavy: running without a build slot (HTTP %s)\n' "$http" >&2
          heavy_ticket="" ;;
      esac
      "$@"
      rc=$?
      heavy_release
      trap - INT TERM HUP
      exit "$rc"
    }

    # An absolute path for PATH (relative ones are from here; the folder needn't exist).
    abs_path() {
      case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$(pwd -P)" "${1#./}" ;;
      esac
    }

    \#(projectStatusScript)

    \#(projectSharedScript)

    \#(inboxScript)

    \#(portfolioScript)

    cmd_project() {
      case "${1:-}" in
        add) ;;
        status) shift; cmd_project_status "$@"; return ;;
        rename) shift; cmd_project_rename "$@"; return ;;
        set) shift; cmd_project_set "$@"; return ;;
        *) die "project: try claudedeck project add PATH [--name NAME] [--group GROUP] [--create], project status, project rename PROJECT NEWNAME [--folder], or project set PROJECT --shared|--no-shared" ;;
      esac
      shift
      path=""; name=""; group=""; create=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --name) [ $# -ge 2 ] || die "project add: --name needs a name"; name=$2; shift ;;
          --name=*) name=${1#*=} ;;
          --group) [ $# -ge 2 ] || die "project add: --group needs a name"; group=$2; shift ;;
          --group=*) group=${1#*=} ;;
          --create) create=1 ;;
          --json) json=1 ;;
          -*) die "project add: unknown option $1" ;;
          *) [ -z "$path" ] || die "project add: one PATH only"; path=$1 ;;
        esac
        shift
      done
      [ -n "$path" ] || die "project add: which folder?"
      need_session
      call /projects --data-urlencode "path=$(abs_path "$path")" --data-urlencode "name=$name" \
        --data-urlencode "group=$group" --data-urlencode "create=$create" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_project_rename() {
      project=""; name=""; folder=0; n=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --folder) folder=1 ;;
          --json) json=1 ;;
          -*) die "project rename: unknown option $1" ;;
          *)
            n=$((n + 1))
            case $n in 1) project=$1 ;; 2) name=$1 ;; *) die "project rename: PROJECT NEWNAME (quote a name with spaces)" ;; esac ;;
        esac
        shift
      done
      [ -n "$project" ] && [ -n "$name" ] || die "project rename: PROJECT NEWNAME [--folder]"
      if [ "$folder" = 1 ]; then
        case "$name" in */*|.|..) die "project rename: the new folder name can't contain / or be . or .." ;; esac
      fi
      need_session
      # Moving the folder may also update ServerPlan's paths: up to a minute.
      max_time=90
      call "/projects/$(project_ref "$project")/rename" --data-urlencode "name=$name" --data-urlencode "folder=$folder" \
        --data-urlencode "format=$(fmt)"
      finish
    }

    # Launch options shared by new and preset set: permission mode, allowed tools (one per line),
    # model, effort. Returns 1 when $1 isn't one of them (the caller handles it); sets $taken.
    launch_option() {
      taken=1
      case "$1" in
        --permission-mode) [ $# -ge 2 ] || die "$cmd: --permission-mode needs a mode"; mode=$2; taken=2 ;;
        --permission-mode=*) mode=${1#*=} ;;
        --allow) [ $# -ge 2 ] || die "$cmd: --allow needs a tool rule"; add_allow "$2"; taken=2 ;;
        --allow=*) add_allow "${1#*=}" ;;
        --model) [ $# -ge 2 ] || die "$cmd: --model needs a model"; model=$2; taken=2 ;;
        --model=*) model=${1#*=} ;;
        --effort) [ $# -ge 2 ] || die "$cmd: --effort needs low, medium, high, xhigh or max"; effort=$2; taken=2 ;;
        --effort=*) effort=${1#*=} ;;
        --add-dir) [ $# -ge 2 ] || die "$cmd: --add-dir needs a folder"; add_add_dir "$2"; taken=2 ;;
        --add-dir=*) add_add_dir "${1#*=}" ;;
        *) return 1 ;;
      esac
      return 0
    }

    add_allow() {
      case "$1" in *"
    "*) die "$cmd: --allow takes one rule per flag" ;; esac
      [ -n "$1" ] || die "$cmd: --allow needs a tool rule"
      allow="$allow${allow:+
    }$1"
    }

    add_add_dir() {
      [ -n "$1" ] || die "$cmd: --add-dir needs a folder"
      case "$1" in /*|"~"|"~/"*) d=$1 ;; *) d=$(cd "$1" 2>/dev/null && pwd -P) || die "$cmd: --add-dir: no such folder: $1" ;; esac
      add_dir="$add_dir${add_dir:+
    }$d"
    }

    check_launch_options() {
      case "$mode" in ""|default|manual|acceptEdits|plan|auto|dontAsk|bypassPermissions) ;;
        *) die "$cmd: --permission-mode is default, acceptEdits, plan, auto, dontAsk, manual or bypassPermissions" ;; esac
      case "$effort" in ""|low|medium|high|xhigh|max) ;; *) die "$cmd: --effort is low, medium, high, xhigh or max" ;; esac
    }

    # A project reference in a URL path (an absolute path for ./ and ../).
    project_ref() {
      p=$1
      case "$p" in
        /*|./*|../*) p=$(abs_path "$p") ;;
      esac
      printf '%s' "$p" | sed 's/%/%25/g; s/\//%2F/g; s/ /%20/g; s/?/%3F/g; s/#/%23/g'
    }

    cmd_new() {
      cmd=new; project=self; name=""; prompt=""; worktree=""; mode=""; allow=""; model=""; effort=""; add_dir=""; skill=""; queue=0; account=""; agent=""
      while [ $# -gt 0 ]; do
        if launch_option "$@"; then shift "$taken"; continue; fi
        case "$1" in
          --agent) [ $# -ge 2 ] || die "new: --agent needs claude, antigravity or codex"; agent=$2; shift ;;
          --agent=*) agent=${1#*=} ;;
          --skill) [ $# -ge 2 ] || die "new: --skill needs a skill name"; skill=$2; shift ;;
          --skill=*) skill=${1#*=} ;;
          --queue) queue=1 ;;
          --account) [ $# -ge 2 ] || die "new: --account needs a name or auto"; account=$2; shift ;;
          --account=*) account=${1#*=} ;;
          --project) [ $# -ge 2 ] || die "new: --project needs an id, name or path"; project=$2; shift ;;
          --project=*) project=${1#*=} ;;
          --name) [ $# -ge 2 ] || die "new: --name needs a name"; name=$2; shift ;;
          --name=*) name=${1#*=} ;;
          --prompt) [ $# -ge 2 ] || die "new: --prompt needs text (- reads stdin)"; prompt=$2; shift ;;
          --prompt=*) prompt=${1#*=} ;;
          --worktree) [ $# -ge 2 ] || die "new: --worktree needs a name"; worktree=$2; shift ;;
          --worktree=*) worktree=${1#*=} ;;
          --json) json=1 ;;
          *) die "new: unknown argument $1" ;;
        esac
        shift
      done
      [ -n "$project" ] || die "new: --project needs an id, name or path"
      [ "$prompt" = "-" ] && prompt=$(cat)
      check_launch_options
      skill=${skill#/}
      case "$skill" in *[!A-Za-z0-9._:-]*) die "new: --skill is a skill name (letters, digits, . _ - and plugin:name)" ;; esac
      case "$account" in *[!a-z0-9-]*) die "new: --account is an account name (see claudedeck account list) or auto" ;; esac
      case "$agent" in ""|claude|antigravity|agy|gemini|codex|gpt|openai|chatgpt) ;; *) die "new: --agent is claude, antigravity or codex" ;; esac
      ref=$(project_ref "$project")
      need_session
      call "/projects/$ref/sessions" --data-urlencode "name=$name" --data-urlencode "prompt=$prompt" \
        --data-urlencode "worktree=$worktree" --data-urlencode "permission_mode=$mode" --data-urlencode "allow=$allow" \
        --data-urlencode "add_dir=$add_dir" \
        --data-urlencode "model=$model" --data-urlencode "effort=$effort" --data-urlencode "skill=$skill" \
        --data-urlencode "queue=$queue" --data-urlencode "account=$account" --data-urlencode "agent=$agent" --data-urlencode "format=$(fmt)"
      finish
    }

    # Settings > Coding Agents turned the agent off: the app leaves a marker next to this script.
    agent_off() {
      self_dir=$(dirname "${CLAUDEDECK_CLI:-$0}")
      [ -e "$self_dir/agent-off-$1" ] && die "$2 is turned off in ClaudeDeck (Settings > Coding Agents)" 4
      return 0
    }

    cmd_codex() {
      action=${1:-help}
      [ $# -gt 0 ] && shift
      agent_off codex Codex
      codex_bin=${CLAUDEDECK_CODEX_PATH:-}
      if [ -z "$codex_bin" ]; then
        codex_bin=$(command -v codex 2>/dev/null || true)
        for p in /opt/homebrew/bin/codex /usr/local/bin/codex "$HOME/.local/bin/codex"; do
          [ -n "$codex_bin" ] && break
          [ -x "$p" ] && codex_bin=$p
        done
      fi
      [ -n "$codex_bin" ] || die "codex: the Codex CLI isn't installed (npm install -g @openai/codex)" 1
      case "$action" in
        run)
          prompt=""; cwd=""; model=""; effort=""; mode=""; timeout=600
          while [ $# -gt 0 ]; do
            case "$1" in
              --prompt) [ $# -ge 2 ] || die "codex run: --prompt needs text (- reads stdin)"; prompt=$2; shift ;;
              --prompt=*) prompt=${1#*=} ;;
              --cwd) [ $# -ge 2 ] || die "codex run: --cwd needs a folder"; cwd=$2; shift ;;
              --model) [ $# -ge 2 ] || die "codex run: --model needs a model"; model=$2; shift ;;
              --effort) [ $# -ge 2 ] || die "codex run: --effort needs a level"; effort=$2; shift ;;
              --mode) [ $# -ge 2 ] || die "codex run: --mode is auto or plan"; mode=$2; shift ;;
              --timeout) [ $# -ge 2 ] || die "codex run: --timeout needs seconds"; timeout=$2; shift ;;
              *) die "codex run: unknown argument $1" ;;
            esac
            shift
          done
          [ "$prompt" = "-" ] && prompt=$(cat)
          [ -n "$prompt" ] || die "codex run: give --prompt TEXT (or - for stdin)"
          case "$timeout" in ''|*[!0-9]*) die "codex run: --timeout is whole seconds" ;; esac
          case "$mode" in ""|auto|plan) ;; *) die "codex run: --mode is auto or plan" ;; esac
          case "$effort" in ""|minimal|low|medium|high|xhigh) ;; *) die "codex run: --effort is minimal, low, medium, high or xhigh" ;; esac
          [ -z "$cwd" ] || cd "$cwd" || die "codex run: no folder $cwd"
          set -- exec --skip-git-repo-check --color never -c check_for_update_on_startup=false
          [ -n "$model" ] && set -- "$@" -m "$model"
          [ -n "$effort" ] && set -- "$@" -c "model_reasoning_effort=\"$effort\""
          if [ "$mode" = plan ]; then set -- "$@" -s read-only; else set -- "$@" -s workspace-write; fi
          # exec never asks: what would need approval fails instead.
          # codex exec prints its progress on stderr and the answer on stdout.
          "$codex_bin" "$@" -- "$prompt" 2>/dev/null </dev/null &
          pid=$!
          # Its own output closed: a caller reading ours through a pipe isn't held until it fires.
          ( sleep "$timeout"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 </dev/null &
          watchdog=$!
          wait "$pid"; code=$?
          kill "$watchdog" 2>/dev/null
          [ "$code" -ge 128 ] && die "codex run: timed out after ${timeout}s" 3
          exit "$code" ;;
        status) exec "$codex_bin" login status ;;
        *) die "codex: try claudedeck codex run --prompt TEXT|- [--cwd DIR] [--model M] [--effort L] [--mode auto|plan] [--timeout S], codex status" ;;
      esac
    }

    cmd_agy() {
      action=${1:-help}
      [ $# -gt 0 ] && shift
      agent_off antigravity Antigravity
      agy_bin=${CLAUDEDECK_AGY_PATH:-}
      if [ -z "$agy_bin" ]; then
        agy_bin=$(command -v agy 2>/dev/null || true)
        for p in /opt/homebrew/bin/agy /usr/local/bin/agy "$HOME/.local/bin/agy"; do
          [ -n "$agy_bin" ] && break
          [ -x "$p" ] && agy_bin=$p
        done
      fi
      [ -n "$agy_bin" ] || die "agy: the Antigravity CLI isn't installed (brew install --cask antigravity-cli)" 1
      case "$action" in
        run)
          prompt=""; cwd=""; model=""; effort=""; mode=""; timeout=600; json=0
          while [ $# -gt 0 ]; do
            case "$1" in
              --prompt) [ $# -ge 2 ] || die "agy run: --prompt needs text (- reads stdin)"; prompt=$2; shift ;;
              --prompt=*) prompt=${1#*=} ;;
              --cwd) [ $# -ge 2 ] || die "agy run: --cwd needs a folder"; cwd=$2; shift ;;
              --model) [ $# -ge 2 ] || die "agy run: --model needs a model (agy models)"; model=$2; shift ;;
              --effort) [ $# -ge 2 ] || die "agy run: --effort needs a level"; effort=$2; shift ;;
              --mode) [ $# -ge 2 ] || die "agy run: --mode is accept-edits, auto or plan"; mode=$2; shift ;;
              --timeout) [ $# -ge 2 ] || die "agy run: --timeout needs seconds"; timeout=$2; shift ;;
              --json) json=1 ;;
              *) die "agy run: unknown argument $1" ;;
            esac
            shift
          done
          [ "$prompt" = "-" ] && prompt=$(cat)
          [ -n "$prompt" ] || die "agy run: give --prompt TEXT (or - for stdin)"
          case "$timeout" in ''|*[!0-9]*) die "agy run: --timeout is whole seconds" ;; esac
          case "$mode" in ""|accept-edits|auto|plan) ;; *) die "agy run: --mode is accept-edits, auto or plan" ;; esac
          [ -z "$cwd" ] || cd "$cwd" || die "agy run: no folder $cwd"
          set -- -p "$prompt" --print-timeout "${timeout}s"
          [ -n "$model" ] && set -- "$@" --model "$model"
          [ -n "$effort" ] && set -- "$@" --effort "$effort"
          # Headless agy refuses tool calls that would ask; auto lets image generation and edits run.
          set -- "$@" --mode "${mode:-auto}"
          if [ "$json" = 1 ]; then set -- "$@" --output-format json; else set -- "$@" --output-format text; fi
          AGY_CLI_OSC7501=off exec "$agy_bin" "$@" ;;
        usage) exec "$agy_bin" usage "$@" ;;
        models) exec "$agy_bin" models "$@" ;;
        *) die "agy: try claudedeck agy run --prompt TEXT|- [--cwd DIR] [--model M] [--effort L] [--mode M] [--timeout S] [--json], agy usage, agy models" ;;
      esac
    }

    cmd_preset() {
      cmd=preset; action=${1:-show}
      [ $# -gt 0 ] && shift
      case "$action" in show|set|clear) ;; *) die "preset: try claudedeck preset show|set|clear PROJECT" ;; esac
      cmd="preset $action"; project=""; mode=""; allow=""; model=""; effort=""; add_dir=""; compact_at=""; mcp_only=""
      while [ $# -gt 0 ]; do
        if [ "$action" = set ] && launch_option "$@"; then shift "$taken"; continue; fi
        case "$action:$1" in
          set:--compact-at) [ $# -ge 2 ] || die "$cmd: --compact-at needs tokens (90k, 120000) or off"; compact_at=$2; shift; shift; continue ;;
          set:--compact-at=*) compact_at=${1#*=}; shift; continue ;;
          set:--mcp-only) [ $# -ge 2 ] || die "$cmd: --mcp-only needs server names (a,b) or off"; mcp_only=$2; shift; shift; continue ;;
          set:--mcp-only=*) mcp_only=${1#*=}; shift; continue ;;
        esac
        case "$1" in
          --json) json=1 ;;
          -*) die "$cmd: unknown option $1" ;;
          *) [ -z "$project" ] || die "$cmd: one PROJECT only"; project=$1 ;;
        esac
        shift
      done
      check_launch_options
      need_session
      if [ "$action" = show ] && [ -z "$project" ]; then
        call /presets -G --data-urlencode "format=$(fmt)"
        finish
      fi
      [ -n "$project" ] || die "$cmd: which project? (an id, a name, a path or self)"
      ref=$(project_ref "$project")
      case "$action" in
        show) call "/projects/$ref/preset" -G --data-urlencode "format=$(fmt)" ;;
        set)
          [ -n "$mode$allow$model$effort$add_dir$compact_at$mcp_only" ] || die "preset set: give --permission-mode, --allow, --model, --effort, --add-dir, --compact-at or --mcp-only (preset clear removes it)"
          call "/projects/$ref/preset" --data-urlencode "permission_mode=$mode" --data-urlencode "allow=$allow" --data-urlencode "add_dir=$add_dir" \
            --data-urlencode "model=$model" --data-urlencode "effort=$effort" --data-urlencode "compact_at=$compact_at" \
            --data-urlencode "mcp_only=$mcp_only" \
            --data-urlencode "format=$(fmt)" ;;
        clear) call "/projects/$ref/preset" --data-urlencode "clear=1" --data-urlencode "format=$(fmt)" ;;
      esac
      finish
    }

    cmd_model() {
      cmd=model; action=${1:-}
      [ $# -gt 0 ] && shift
      [ "$action" = replace ] || die "model: try claudedeck model replace FROM TO"
      cmd="model replace"; from=""; to=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "$cmd: unknown option $1" ;;
          *) if [ -z "$from" ]; then from=$1; elif [ -z "$to" ]; then to=$1; else die "$cmd: FROM TO only"; fi ;;
        esac
        shift
      done
      [ -n "$from" ] && [ -n "$to" ] || die "$cmd: give FROM and TO (claudedeck model replace claude-opus-5-5 claude-opus-5-6)"
      need_session
      call /models/replace --data-urlencode "from=$from" --data-urlencode "to=$to" --data-urlencode "format=$(fmt)"
      finish
    }

    cmd_queue() {
      action=${1:-list}
      [ $# -gt 0 ] && shift
      id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          -*) die "queue $action: unknown option $1" ;;
          *) [ -z "$id" ] || die "queue $action: one QID only"; id=$1 ;;
        esac
        shift
      done
      case "$action" in
        list) [ -z "$id" ] || die "queue list takes no id"; need_session; call /queue -G --data-urlencode "format=$(fmt)" ;;
        show) check_id "$id" "queue show"; need_session; call "/queue/$id" -G --data-urlencode "format=$(fmt)" ;;
        cancel) check_id "$id" "queue cancel"; need_session; call "/queue/$id/cancel" --data-urlencode "format=$(fmt)" ;;
        *) die "queue: try claudedeck queue list | show QID | cancel QID" ;;
      esac
      finish
    }

    cmd_account() {
      action=${1:-list}
      [ $# -gt 0 ] && shift
      to=""; main=""; at=""; projects=""; reserve_set=0; name=""
      while [ $# -gt 0 ]; do
        case "$1" in
          [!-]*) [ "$action" = remove ] && [ -z "$name" ] || die "account $action: unknown argument $1"; name=$1 ;;
          --to) [ "$action" = switch ] && [ $# -ge 2 ] || die "account: --to NAME goes with switch"; to=$2; shift ;;
          --to=*) [ "$action" = switch ] || die "account: --to goes with switch"; to=${1#*=} ;;
          --main) [ "$action" = reserve ] && [ $# -ge 2 ] || die "account: --main NAME goes with reserve"; main=$2; reserve_set=1; shift ;;
          --main=*) [ "$action" = reserve ] || die "account: --main goes with reserve"; main=${1#*=}; reserve_set=1 ;;
          --at) [ "$action" = reserve ] && [ $# -ge 2 ] || die "account: --at PERCENT|off goes with reserve"; at=$2; reserve_set=1; shift ;;
          --at=*) [ "$action" = reserve ] || die "account: --at goes with reserve"; at=${1#*=}; reserve_set=1 ;;
          --projects) [ "$action" = reserve ] && [ $# -ge 2 ] || die "account: --projects A,B goes with reserve"; projects=$2; reserve_set=1; shift ;;
          --projects=*) [ "$action" = reserve ] || die "account: --projects goes with reserve"; projects=${1#*=}; reserve_set=1 ;;
          --json) json=1 ;;
          *) die "account $action: unknown argument $1" ;;
        esac
        shift
      done
      case "$to" in *[!a-z0-9-]*) die "account switch: --to is an account name (see claudedeck account list)" ;; esac
      case "$name" in *[!a-z0-9-]*) die "account remove: NAME is an account name (see claudedeck account list)" ;; esac
      need_session
      case "$action" in
        list) call /accounts -G --data-urlencode "format=$(fmt)" ;;
        current) call /accounts/current -G --data-urlencode "format=$(fmt)" ;;
        switch) call /accounts/switch --data-urlencode "to=$to" --data-urlencode "format=$(fmt)" ;;
        remove) [ -n "$name" ] || die "account remove: give the account's NAME (see claudedeck account list)"
          max_time=600 # idle sessions on it are stopped and resumed on default one by one
          call /accounts/remove --data-urlencode "name=$name" --data-urlencode "format=$(fmt)" ;;
        reserve)
          if [ "$reserve_set" = 1 ]; then
            case "$at" in ""|off|[0-9]|[0-9][0-9]|100) ;; *) die "account reserve: --at is a percent 0-100 or off" ;; esac
            call /accounts/reserve --data-urlencode "main=$main" --data-urlencode "at=$at" \
              --data-urlencode "projects=$projects" --data-urlencode "projects_given=$([ -n "$projects" ] && echo 1 || echo 0)" \
              --data-urlencode "format=$(fmt)"
          else
            call /accounts/reserve -G --data-urlencode "format=$(fmt)"
          fi ;;
        *) die "account: try claudedeck account list | current | switch [--to NAME] | remove NAME | reserve [--main NAME] [--at PERCENT|off] [--projects A,B]" ;;
      esac
      finish
    }

    # claudedeck server …: the app calls ServerPlan (this command never has its token).
    srv() { # NAME [GET] CURL-ARGS...
      srv_name=$1; shift
      if [ "${1:-}" = GET ]; then shift; set -- -G "$@"; fi
      call "/server/$srv_name" "$@" --data-urlencode "format=$(fmt)"
    }

    # Follows a deploy: new log lines and status changes until it ends (0 success, 1 failed).
    deploy_wait() {
      since=0; last=""
      while :; do
        max_time=45
        srv deploy-status GET --data-urlencode "id=$1" --data-urlencode "wait=25" --data-urlencode "since=$since" \
          --data-urlencode "status=$last"
        case "$http" in 2??) ;; *) finish ;; esac
        [ -n "$body" ] && printf '%s\n' "$body"
        if [ -n "$next" ]; then since=${next%%:*}; last=${next#*:}; fi
        [ "$code" = 124 ] && continue
        exit "$code"
      done
    }

    # poll_wait COMMAND PARAM VALUE: long polls (25 s each) a local run or a clone job until it
    # ends, printing what's new (0 done, 1 failed).
    poll_wait() {
      since=""
      while :; do
        max_time=45
        srv "$1" GET --data-urlencode "$2=$3" --data-urlencode "wait=25" --data-urlencode "since=$since"
        case "$http" in 2??) ;; *) finish ;; esac
        [ -n "$body" ] && printf '%s\n' "$body"
        [ -n "$next" ] && since=$next
        [ "$code" = 124 ] && continue
        exit "$code"
      done
    }

    cmd_server() {
      sub=${1:-}; [ $# -gt 0 ] && shift
      follow_approval=1
      case "$sub" in
        ""|help) usage; exit 0 ;;
        env|local-env|server-env) cmd_server_vars "$sub" "$@"; return ;;
      esac
      p1=""; p2=""; p3=""; p4=""; n=0
      wait=0; follow=0; force=0; websocket=0; stdin=0; file=""; static=0; clean=1
      tail=""; server=""; sproject=""; sname=""; port=""; volume=""; dockerfile=""; target=""
      local_db=0; write=0; no_cache=0; revoke=0; database=""; ws=""; clean_set=""; ssl=""
      approval=""; years=""; no_dns=0; refresh=0; dry_run=0
      since=""; until_t=""; timestamps=0; saved=0; renew_yes=0; log_file=""; grep_text=""; images=""; volumes=0; no_build_cache=0; no_containers=0; rl_paths=""; rl_rate=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          --static) static=1 ;;
          --no-clean-urls) clean=0; clean_set=0 ;;
          --clean-urls) clean_set=1 ;;
          --wait) wait=1 ;;
          --follow|-f) follow=1 ;;
          --force) force=1 ;;
          --websocket) websocket=1; ws=1 ;;
          --no-websocket) ws=0 ;;
          --ssl) ssl=1 ;;
          --no-ssl) ssl=0 ;;
          --local) local_db=1 ;;
          --write) write=1 ;;
          --no-cache) no_cache=1 ;;
          --revoke) revoke=1 ;;
          --no-dns) no_dns=1 ;;
          --refresh) refresh=1 ;;
          --dry-run) dry_run=1 ;;
          --no-wait) no_wait=1 ;;
          --volumes) volumes=1 ;;
          --no-build-cache) no_build_cache=1 ;;
          --no-containers) no_containers=1 ;;
          --from-file) [ $# -ge 2 ] || die "server $sub: --from-file needs a file"; file=$2; shift ;;
          -) stdin=1 ;;
          --timestamps) timestamps=1 ;;
          --saved) saved=1 ;;
          --yes) renew_yes=1 ;;
          --tail|--server|--project|--name|--port|--volume|--dockerfile|--target|--database|--approval|--years|--since|--until|--grep|--images|--paths|--rate|--file)
            [ $# -ge 2 ] || die "server $sub: $1 needs a value"
            case "$1" in
              --file) log_file=$2 ;; --tail) tail=$2 ;; --server) server=$2 ;; --project) sproject=$2 ;; --name) sname=$2 ;;
              --port) port=$2 ;; --volume) volume=$2 ;; --dockerfile) dockerfile=$2 ;; --target) target=$2 ;;
              --database) database=$2 ;; --approval) approval=$2 ;; --years) years=$2 ;;
              --since) since=$2 ;; --until) until_t=$2 ;; --grep) grep_text=$2 ;; --images) images=$2 ;;
              --paths) rl_paths=$2 ;; --rate) rl_rate=$2 ;;
            esac
            shift ;;
          -*) die "server $sub: unknown option $1" ;;
          *)
            n=$((n + 1))
            case $n in 1) p1=$1 ;; 2) p2=$1 ;; 3) p3=$1 ;; 4) p4=$1 ;; *) die "server $sub: too many arguments" ;; esac
            ;;
        esac
        shift
      done
      for number in "$tail" "$port"; do
        case "$number" in ""|*[!0-9]*) [ -z "$number" ] || die "server $sub: not a number: $number" ;; esac
      done
      args() { [ "$n" -eq "$1" ] || die "server $sub: $2"; }
      case "$sub" in
        list|projects|dirs|features|cloudflare|deployments|health|containers|ports|logs|deploy|deploy-status|container|scan|project|dockerfile|db|domain|dns|zone|ns|static|sync) ;;
        sql|local|git|refresh|build|pull-deploy|diagnose|deploy-cancel|pg|balance|stats|disk|prune|ratelimit|paths|image) ;;
        *) die "server: unknown command $sub (claudedeck help)" ;;
      esac
      case "$sub" in
        list|projects|dirs|features|deployments|balance) args 0 "no arguments" ;;
        cloudflare) case "$p1" in "") ;; purge|ssl|ssl-full) args 2 "cloudflare $p1 BASE" ;;
          *) die "server cloudflare: purge, ssl or ssl-full BASE" ;; esac ;;
        sql) if [ "$stdin" = 1 ]; then args 1 "sql PROJECT - (the query on stdin)"; else args 2 "sql PROJECT QUERY"; fi ;;
        local) case "$p1" in run|status|logs|stop) args 2 "local $p1 PROJECT" ;;
          *) die "server local: run, status, logs or stop PROJECT" ;; esac ;;
        git) case "$p1" in branches|pull|push) args 2 "git $p1 PROJECT" ;; switch) args 3 "git switch PROJECT BRANCH" ;;
          *) die "server git: branches, pull or push PROJECT, or switch PROJECT BRANCH" ;; esac ;;
        refresh|build|pull-deploy) args 1 "which project?" ;;
        diagnose) if [ "$p1" = fix ]; then args 3 "diagnose fix PROJECT ACTION"; else args 1 "diagnose PROJECT"; fi ;;
        deploy-cancel) args 1 "which deployment?"; case "$p1" in *[!0-9]*) die "server deploy-cancel: a deployment id" ;; esac ;;
        pg) case "$p1" in databases|users) args 2 "pg $p1 SERVER" ;; user-add) args 4 "pg user-add SERVER USERNAME PROJECT" ;;
          grant) args 4 "pg grant SERVER USER DB" ;; clone) args 4 "pg clone SERVER DB TARGET" ;;
          drop) args 3 "pg drop SERVER DB" ;;
          *) die "server pg: databases, users, user-add, grant, clone or drop" ;; esac ;;
        image) [ "$p1" = rm ] || die "server image: try server image rm SERVER NAME:TAG"; args 3 "image rm SERVER NAME:TAG" ;;
        health|containers|ports|stats|disk) args 1 "which server?" ;;
        prune) args 1 "which server?"
          case "$images" in ""|dangling|unused|none) ;; *) die "server prune: --images is dangling, unused or none" ;; esac ;;
        ratelimit) case "$p1" in show|set|clear) args 2 "ratelimit $p1 HOST" ;; *) die "server ratelimit: show, set or clear HOST" ;; esac
          [ "$p1" = set ] || [ -z "$rl_paths$rl_rate" ] || die "server ratelimit: --paths and --rate go with set" ;;
        logs) args 2 "logs SERVER CONTAINER" ;;
        paths) [ "$p1" = relocate ] || die "server paths: try server paths relocate OLD_PREFIX NEW_PREFIX [--dry-run]"
          args 3 "paths relocate OLD_PREFIX NEW_PREFIX"
          case "$p2" in /*) ;; *) die "server paths relocate: OLD_PREFIX must be an absolute path" ;; esac
          case "$p3" in /*) ;; *) die "server paths relocate: NEW_PREFIX must be an absolute path" ;; esac ;;
        deploy) args 1 "which project?" ;;
        deploy-status) args 1 "which deployment?"; case "$p1" in *[!0-9]*) die "server deploy-status: a deployment id" ;; esac ;;
        container) args 3 "container SERVER CONTAINER ACTION"
          case "$p3" in start|stop|restart|logs|stats|inspect|status|env|recreate|pull|remove) ;;
            *) die "server container: logs, stats, inspect, status, env, start, stop, restart, recreate, pull or remove" ;; esac ;;
        scan) args 1 "which folder?" ;;
        project) case "$p1" in show|set|rm) args 2 "project $p1 PROJECT" ;; *) die "server project: show, set or rm PROJECT" ;; esac ;;
        dockerfile) case "$p1" in template) args 2 "dockerfile template PROJECT" ;;
          write) args 2 "dockerfile write PROJECT"
            [ -n "$file" ] || [ "$stdin" = 1 ] || die "server dockerfile write: --from-file FILE or - (stdin)"
            [ -z "$file" ] || [ -r "$file" ] || die "server dockerfile write: can't read $file" ;;
          *) die "server dockerfile: template or write PROJECT" ;; esac ;;
        db) case "$p1" in create) args 2 "db create PROJECT" ;; clone-for-local) args 2 "db clone-for-local PROJECT" ;;
          clone-status) args 2 "db clone-status JOB" ;;
          *) die "server db: create PROJECT, clone-for-local PROJECT or clone-status JOB" ;; esac ;;
        domain) case "$p1" in list) args 1 "domain list" ;;
          add) if [ "$static" = 1 ]; then args 4 "domain add --static SERVER SUBDOMAIN BASE"; else args 4 "domain add PROJECT SUBDOMAIN BASE"; fi ;;
          set|apply|nginx|purge|check|rm) args 2 "domain $p1 DOMAIN" ;;
          buy) args 2 "domain buy DOMAIN --approval DECISION_ID"
            [ -n "$approval" ] || die "server domain buy: --approval DECISION_ID (ask the owner first with claudedeck decide, then pass its id)"
            case "$years" in ""|1|2) ;; *) die "server domain buy: --years is 1 or 2" ;; esac ;;
          renew) args 2 "domain renew DOMAIN --approval DECISION_ID [--yes]"
            [ -n "$approval" ] || die "server domain renew: --approval DECISION_ID (ask the owner first with claudedeck decide, then pass its id)" ;;
          *) die "server domain: list, add, set, apply, nginx, purge, check, buy, renew or rm" ;; esac ;;
        static) [ "$p1" = add ] || die "server static: try server static add SERVER BASE"; args 3 "static add SERVER BASE" ;;
        sync) args 2 "sync DOMAIN FOLDER"
          [ -d "$p2" ] || die "server sync: not a folder: $p2"
          # Absolute, symlinks resolved: the panel checks it's inside a registered project dir.
          folder=$(cd -P -- "$p2" && pwd -P) || die "server sync: can't open $p2" ;;
        dns) [ "$p1" = sync ] || die "server dns: try server dns sync DOMAIN"; args 2 "dns sync DOMAIN" ;;
        zone) [ "$p1" = add ] || die "server zone: try server zone add NAME"; args 2 "zone add NAME" ;;
        ns) [ "$p1" = set ] || die "server ns: try server ns set DOMAIN"; args 2 "ns set DOMAIN" ;;
      esac
      case "$since" in ""|*[!0-9A-Za-z:.+-]*) [ -z "$since" ] || die "server $sub: --since is a time (2026-11-20T10:00:00Z) or a duration (10m, 2h)" ;; esac
      case "$until_t" in ""|*[!0-9A-Za-z:.+-]*) [ -z "$until_t" ] || die "server $sub: --until is a time (2026-11-20T10:00:00Z) or a duration (10m, 2h)" ;; esac
      # `container SERVER CONTAINER logs` is `logs SERVER CONTAINER`.
      if [ "$sub" = container ] && [ "$p3" = logs ]; then sub=logs; fi
      need_session
      case "$sub" in
        cloudflare)
          case "$p1" in
            "") srv cloudflare GET ;;
            purge) srv zone-purge --data-urlencode "base=$p2" ;;
            ssl) srv ssl GET --data-urlencode "base=$p2" ;;
            ssl-full) srv ssl-full --data-urlencode "base=$p2" ;;
          esac ;;
        list|projects|dirs|features) srv "$sub" GET ;;
        balance) max_time=75; srv balance GET --data-urlencode "refresh=$refresh" ;;
        deployments) srv deployments GET --data-urlencode "project=$sproject" ;;
        health|containers) srv "$sub" GET --data-urlencode "server=$p1" ;;
        ports) srv ports GET --data-urlencode "server=$p1" ;;
        ratelimit)
          case "$p1" in
            show) max_time=75; srv ratelimit-show GET --data-urlencode "host=$p2" ;;
            # The owner has 2 minutes to answer (an existing rule is replaced; a clear always asks).
            set) max_time=240; srv ratelimit-set --data-urlencode "host=$p2" --data-urlencode "paths=$rl_paths" --data-urlencode "rate=$rl_rate" ;;
            clear) max_time=240; srv ratelimit-clear --data-urlencode "host=$p2" ;;
          esac ;;
        stats) max_time=75; srv stats GET --data-urlencode "server=$p1" ;;
        paths)
          # A real run waits for the owner (2 minutes).
          if [ "$dry_run" = 1 ]; then max_time=75; else max_time=220; fi
          srv paths-relocate --data-urlencode "old=$p2" --data-urlencode "new=$p3" --data-urlencode "dry_run=$dry_run" ;;
        disk) max_time=75; srv disk GET --data-urlencode "server=$p1" ;;
        prune)
          # The owner has 2 minutes to answer, then docker may take a while.
          max_time=330
          srv prune --data-urlencode "server=$p1" --data-urlencode "images=${images:-dangling}" --data-urlencode "volumes=$volumes" \
            --data-urlencode "build_cache=$((1 - no_build_cache))" --data-urlencode "containers=$((1 - no_containers))" ;;
        logs)
          if [ "$saved" = 1 ]; then
            [ "$follow" = 0 ] || die "server logs: --saved doesn't go with --follow"
            srv logs GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" --data-urlencode "tail=$tail" \
              --data-urlencode "saved=1" --data-urlencode "file=$log_file"
            finish
          fi
          [ -z "$log_file" ] || die "server logs: --file goes with --saved"
          if [ "$follow" = 1 ]; then
            first=${tail:-100}
            while :; do
              max_time=45
              srv logs GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" --data-urlencode "tail=$first" --data-urlencode "follow=25" \
                --data-urlencode "since=$since" --data-urlencode "grep=$grep_text" --data-urlencode "timestamps=$timestamps" \
                --data-urlencode "until=$until_t"
              case "$http" in 2??) ;; *) finish ;; esac
              [ -n "$body" ] && printf '%s\n' "$body"
              first=0; since=""
              [ "$code" = 124 ] && continue
              exit "$code"
            done
          fi
          srv logs GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" --data-urlencode "tail=$tail" \
            --data-urlencode "since=$since" --data-urlencode "until=$until_t" --data-urlencode "grep=$grep_text" \
            --data-urlencode "timestamps=$timestamps" ;;
        deploy)
          was_json=$json; json=0
          srv deploy --data-urlencode "project=$p1" --data-urlencode "server=$server" --data-urlencode "force=$force"
          json=$was_json
          case "$http" in 2??) ;; *) finish ;; esac
          if [ "$wait" = 1 ]; then printf '%s\n' "$body"; deploy_wait "$body"; fi
          if [ "$json" = 1 ]; then body="{\"deployment_id\":$body}"; fi
          ;;
        deploy-status)
          [ "$wait" = 1 ] && deploy_wait "$p1"
          srv deploy-status GET --data-urlencode "id=$p1" ;;
        container)
          case "$p3" in
            inspect|status) srv container-inspect GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" ;;
            env) srv container-env GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" ;;
            stats) srv container-stats GET --data-urlencode "server=$p1" --data-urlencode "container=$p2" ;;
            recreate|pull|remove)
              # The owner has 2 minutes to answer, then docker may pull or start for a while.
              max_time=330
              srv "container-$p3" --data-urlencode "server=$p1" --data-urlencode "container=$p2" ;;
            *)
              # The owner has 2 minutes to answer in ClaudeDeck.
              max_time=150
              srv container --data-urlencode "server=$p1" --data-urlencode "container=$p2" --data-urlencode "action=$p3" ;;
          esac ;;
        scan) case "$p1" in *[!0-9]*) dir=$(abs_path "$p1") ;; *) dir=$p1 ;; esac
          max_time=210; srv scan --data-urlencode "dir=$dir" ;;
        project)
          if [ "$p1" = show ]; then srv project-show GET --data-urlencode "project=$p2"
          elif [ "$p1" = rm ]; then max_time=330; srv project-rm --data-urlencode "project=$p2"
          else srv project-set --data-urlencode "project=$p2" --data-urlencode "server=$server" --data-urlencode "port=$port" \
              --data-urlencode "volume=$volume" --data-urlencode "dockerfile=$dockerfile"
          fi ;;
        dockerfile)
          if [ "$p1" = template ]; then srv dockerfile-template GET --data-urlencode "project=$p2"
          else
            if [ -n "$file" ]; then content=$(cat "$file"); else content=$(cat); fi
            srv dockerfile-write --data-urlencode "project=$p2" --data-urlencode "content=$content" --data-urlencode "port=$port"
          fi ;;
        db)
          case "$p1" in
            create) max_time=210; srv db-create --data-urlencode "project=$p2" ;;
            clone-for-local)
              max_time=210
              srv db-clone-local --data-urlencode "project=$p2" --data-urlencode "server=$server" \
                --data-urlencode "database=$database" --data-urlencode "target=$target"
              case "$http" in 2??) ;; *) finish ;; esac
              if [ "$wait" = 1 ] && [ -n "$next" ]; then printf '%s\n' "$body"; poll_wait clone-status id "$next"; fi ;;
            clone-status)
              [ "$wait" = 1 ] && poll_wait clone-status id "$p2"
              srv clone-status GET --data-urlencode "id=$p2" ;;
          esac ;;
        sql)
          if [ "$stdin" = 1 ]; then query=$(cat); else query=$p2; fi
          # A write waits for the owner (2 minutes), then runs up to a minute.
          if [ "$write" = 1 ]; then max_time=220; else max_time=75; fi
          srv sql --data-urlencode "project=$p1" --data-urlencode "query=$query" --data-urlencode "local=$local_db" \
            --data-urlencode "write=$write" ;;
        local)
          case "$p1" in
            run)
              max_time=150
              srv local-run --data-urlencode "project=$p2" --data-urlencode "server=$server" --data-urlencode "port=$port" \
                --data-urlencode "no_cache=$no_cache"
              case "$http" in 2??) ;; *) finish ;; esac
              if [ "$wait" = 1 ]; then printf '%s\n' "$body"; poll_wait local-status project "$p2"; fi ;;
            status)
              [ "$wait" = 1 ] && poll_wait local-status project "$p2"
              srv local-status GET --data-urlencode "project=$p2" ;;
            logs) srv local-logs GET --data-urlencode "project=$p2" --data-urlencode "tail=$tail" ;;
            stop) max_time=75; srv local-stop --data-urlencode "project=$p2" ;;
          esac ;;
        git)
          case "$p1" in
            branches) max_time=75; srv branches GET --data-urlencode "project=$p2" ;;
            pull) max_time=150; srv git-pull --data-urlencode "project=$p2" ;;
            push) max_time=280; srv git-push --data-urlencode "project=$p2" ;;
            switch) max_time=280; srv switch-branch --data-urlencode "project=$p2" --data-urlencode "branch=$p3" ;;
          esac ;;
        refresh) max_time=75; srv refresh --data-urlencode "project=$p1" ;;
        build) max_time=1230; srv build --data-urlencode "project=$p1" --data-urlencode "no_cache=$no_cache" ;;
        pull-deploy)
          was_json=$json; json=0
          max_time=75
          srv pull-deploy --data-urlencode "project=$p1" --data-urlencode "server=$server" --data-urlencode "force=$force"
          json=$was_json
          case "$http" in 2??) ;; *) finish ;; esac
          if [ "$wait" = 1 ]; then printf '%s\n' "$body"; deploy_wait "$body"; fi
          if [ "$json" = 1 ]; then body="{\"deployment_id\":$body}"; fi
          ;;
        diagnose)
          if [ "$p1" = fix ]; then max_time=280; srv diagnose-fix --data-urlencode "project=$p2" --data-urlencode "action=$p3"
          else max_time=150; srv diagnose GET --data-urlencode "project=$p1"
          fi ;;
        deploy-cancel) max_time=150; srv deploy-cancel --data-urlencode "id=$p1" ;;
        pg)
          case "$p1" in
            databases) max_time=75; srv pg-databases GET --data-urlencode "server=$p2" ;;
            users) max_time=75; srv pg-users GET --data-urlencode "server=$p2" ;;
            user-add) max_time=75; srv pg-user-add --data-urlencode "server=$p2" --data-urlencode "username=$p3" --data-urlencode "project=$p4" ;;
            grant) max_time=75; srv pg-grant --data-urlencode "server=$p2" --data-urlencode "username=$p3" --data-urlencode "database=$p4" \
                --data-urlencode "revoke=$revoke" ;;
            clone)
              max_time=210
              srv pg-clone --data-urlencode "server=$p2" --data-urlencode "database=$p3" --data-urlencode "target=$p4" \
                --data-urlencode "project=$sproject"
              case "$http" in 2??) ;; *) finish ;; esac
              if [ "$wait" = 1 ] && [ -n "$next" ]; then printf '%s\n' "$body"; poll_wait clone-status id "$next"; fi ;;
            drop) max_time=330; srv pg-drop --data-urlencode "server=$p2" --data-urlencode "database=$p3" ;;
          esac ;;
        image) max_time=330; srv image-rm --data-urlencode "server=$p2" --data-urlencode "image=$p3" ;;
        domain)
          # Domain writes apply Traefik / nginx / Cloudflare on the panel synchronously: the app
          # waits up to 180 s for them (ServerPlanCLI.slowCallTimeout), plus the owner's 2 minutes.
          if [ "$p1" = set ]; then max_time=330
            srv domain-set --data-urlencode "domain=$p2" --data-urlencode "server=$server" --data-urlencode "port=$port" \
              --data-urlencode "target=$target" --data-urlencode "project=$sproject" --data-urlencode "websocket=$ws" \
              --data-urlencode "clean_urls=$clean_set" --data-urlencode "ssl=$ssl"
          elif [ "$p1" = apply ]; then max_time=210; srv domain-apply --data-urlencode "domain=$p2"
          elif [ "$p1" = nginx ]; then max_time=210; srv domain-nginx --data-urlencode "domain=$p2"
          elif [ "$p1" = purge ]; then max_time=150; srv domain-purge --data-urlencode "domain=$p2"
          elif [ "$p1" = rm ]; then max_time=330; srv domain-rm --data-urlencode "domain=$p2"
          elif [ "$p1" = list ]; then srv domain-list GET --data-urlencode "server=$server"
          elif [ "$p1" = check ]; then max_time=75; srv domain-check GET --data-urlencode "domain=$p2"
          elif [ "$p1" = renew ]; then
            # Without --yes only the free quote; with it the owner's card, then the registrar.
            max_time=330
            srv domain-renew --data-urlencode "domain=$p2" --data-urlencode "approval=$approval" --data-urlencode "yes=$renew_yes"
          elif [ "$p1" = buy ]; then
            # The owner's card answers "pending approval" at once (followed below); then the
            # registrar takes up to 3 minutes.
            max_time=330
            srv domain-buy --data-urlencode "domain=$p2" --data-urlencode "approval=$approval" --data-urlencode "years=${years:-1}" \
              --data-urlencode "no_dns=$no_dns"
          elif [ "$static" = 1 ]; then max_time=210
            srv domain-add --data-urlencode "static=1" --data-urlencode "server=$p2" --data-urlencode "subdomain=$p3" --data-urlencode "base=$p4" \
              --data-urlencode "clean_urls=$clean" --data-urlencode "target=$target"
          else max_time=330
            srv domain-add --data-urlencode "project=$p2" --data-urlencode "subdomain=$p3" --data-urlencode "base=$p4" \
              --data-urlencode "server=$server" --data-urlencode "port=$port" --data-urlencode "websocket=$websocket" --data-urlencode "target=$target"
          fi ;;
        dns) max_time=150; srv dns-sync --data-urlencode "domain=$p2" ;;
        zone) srv zone-add --data-urlencode "name=$p2" ;;
        ns) max_time=150; srv ns-set --data-urlencode "domain=$p2" ;;
        static) max_time=210; srv static-add --data-urlencode "server=$p2" --data-urlencode "base=$p3" ;;
        sync) max_time=600; srv sync --data-urlencode "domain=$p1" --data-urlencode "path=$folder" ;;
      esac
      finish
    }

    # env / local-env / server-env: set reads values from stdin (-) or a file so secrets stay out
    # of the shell history; values are never printed. local-env: overrides only local runs see.
    cmd_server_vars() {
      kind=$1; shift
      follow_approval=1
      action=${1:-}; [ $# -gt 0 ] && shift
      case "$kind:$action" in
        env:get|env:set|env:rescan|env:rm|local-env:get|local-env:set|local-env:unset|server-env:get|server-env:set) ;;
        env:*) die "server env: get, set, rescan or rm" ;;
        local-env:*) die "server local-env: get, set or unset" ;;
        *) die "server server-env: get or set" ;;
      esac
      project=""; vars=""; keys=""; secrets=""; file=""; stdin=0; dry_run=0; env_id=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --no-wait) no_wait=1 ;;
          --json) json=1 ;;
          --dry-run) [ "$action" = rescan ] || die "$kind $action: unknown option $1"; dry_run=1 ;;
          --from-file) [ $# -ge 2 ] || die "$kind set: --from-file needs a file"; file=$2; shift ;;
          --from-file=*) file=${1#*=} ;;
          --secret) [ "$kind" = env ] || die "$kind: --secret is for env set"; [ $# -ge 2 ] || die "env set: --secret needs a key"
            secrets="$secrets${secrets:+,}$2"; shift ;;
          --secret=*) [ "$kind" = env ] || die "$kind: --secret is for env set"; secrets="$secrets${secrets:+,}${1#*=}" ;;
          -) stdin=1 ;;
          -*) die "$kind: unknown option $1" ;;
          *)
            if [ -z "$project" ]; then project=$1
            elif [ "$action" = unset ]; then keys="$keys${keys:+,}$1"
            elif [ "$action" = rm ]; then [ -z "$env_id" ] || die "env rm PROJECT ENV_ID (one row)"; env_id=$1
            else
              case "$1" in *=*) vars="$vars$1
    " ;; *) die "$kind set: KEY=VALUE, not $1" ;; esac
            fi
            ;;
        esac
        shift
      done
      if [ "$kind" = server-env ]; then
        [ -n "$project" ] || die "server-env $action: which server?"
        ref="server=$project"
      else
        [ -n "$project" ] || die "$kind $action: which project?"
        ref="project=$project"
      fi
      case "$kind:$action" in
        *:get)
          need_session
          case "$kind" in env) srv env-get GET --data-urlencode "$ref" ;; *) srv "$kind-get" GET --data-urlencode "$ref" ;; esac
          finish ;;
        env:rescan)
          need_session
          srv env-rescan --data-urlencode "$ref" --data-urlencode "dry_run=$dry_run"
          finish ;;
        env:rm)
          # One row by id (env get shows them); the owner confirms (with the key) in ClaudeDeck.
          case "$env_id" in ''|*[!0-9]*) die "env rm PROJECT ENV_ID (a row id from env get)" ;; esac
          need_session
          max_time=150; srv env-rm --data-urlencode "$ref" --data-urlencode "id=$env_id"
          finish ;;
        local-env:unset)
          [ -n "$keys" ] || die "local-env unset PROJECT KEY..."
          need_session
          srv local-env-unset --data-urlencode "$ref" --data-urlencode "keys=$keys"
          finish ;;
      esac
      if [ -n "$file" ]; then
        [ -r "$file" ] || die "$kind set: can't read $file"
        vars="$vars$(cat "$file")
    "
      fi
      if [ "$stdin" = 1 ]; then vars="$vars$(cat)
    "; fi
      [ -n "$vars" ] || die "$kind set: KEY=VALUE arguments, --from-file FILE, or - for stdin"
      need_session
      srv "$kind-set" --data-urlencode "$ref" --data-urlencode "vars=$vars" --data-urlencode "secret=$secrets"
      finish
    }

    skill_text() {
      cat <<'SKILL'
    \#(skill)
    SKILL
    }

    cmd_skill() {
      [ "${1:-}" = setup ] || die "skill: try claudedeck skill setup [--user|--project] [--force]"
      shift
      where=user; force=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --user) where=user ;;
          --project) where=project ;;
          --force) force=1 ;;
          *) die "skill setup: unknown option $1" ;;
        esac
        shift
      done
      if [ "$where" = project ]; then
        root=$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)
        dir="$root/.claude/skills/claudedeck"
      else
        dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/claudedeck"
      fi
      file="$dir/SKILL.md"
      new=$(skill_text | shasum -a 256 | cut -d ' ' -f 1)
      if [ -f "$file" ]; then
        # The last line records the hash of what ClaudeDeck wrote; anything else is the user's.
        marker=$(tail -n 1 "$file" | sed -n 's/^<!-- claudedeck-skill sha256:\([0-9a-f]*\) -->$/\1/p')
        have=$(sed '$d' "$file" | shasum -a 256 | cut -d ' ' -f 1)
        if [ -n "$marker" ] && [ "$have" = "$marker" ] && [ "$have" = "$new" ]; then
          echo "claudedeck: the skill is up to date: $file"; exit 0
        fi
        if [ "$force" = 0 ] && { [ -z "$marker" ] || [ "$have" != "$marker" ]; }; then
          die "$file was changed by hand; leaving it. Run again with --force to replace it." 4
        fi
      fi
      mkdir -p "$dir" || die "couldn't create $dir" 1
      tmp="$file.tmp.$$"
      if { skill_text && printf '<!-- claudedeck-skill sha256:%s -->\n' "$new"; } > "$tmp" && mv -f "$tmp" "$file"; then
        echo "claudedeck: installed the skill: $file"
      else
        rm -f "$tmp"; die "couldn't write $file" 1
      fi
    }

    json=0
    command_name=${1:-help}
    [ $# -gt 0 ] && shift
    case "$command_name" in
      help|-h|--help) usage ;;
      list) cmd_list "$@" ;;
      open) cmd_open "$@" ;;
      send) cmd_send "$@" ;;
      capture) cmd_capture "$@" ;;
      wait) cmd_wait "$@" ;;
      close) cmd_close "$@" ;;
      remove) cmd_remove "$@" ;;
      restart) cmd_restart "$@" ;;
      resume) cmd_resume "$@" ;;
      compact) cmd_compact "$@" ;;
      remote-control) cmd_remote_control "$@" ;;
      notify) cmd_notify "$@" ;;
      ask) cmd_ask "$@" ;;
      skill) cmd_skill "$@" ;;
      projects) cmd_projects "$@" ;;
      project) cmd_project "$@" ;;
      new) cmd_new "$@" ;;
      agy) cmd_agy "$@" ;;
      codex) cmd_codex "$@" ;;
      preset) cmd_preset "$@" ;;
      model) cmd_model "$@" ;;
      queue) cmd_queue "$@" ;;
      server) cmd_server "$@" ;;
      decide) cmd_decide "$@" ;;
      decision) cmd_decision "$@" ;;
      approval) cmd_approval "$@" ;;
      decisions) cmd_decisions "$@" ;;
      inbox) cmd_inbox "$@" ;;
      app|apps) cmd_app "$@" ;;
      account|accounts) cmd_account "$@" ;;
      sim) cmd_sim "$@" ;;
      usage) cmd_usage "$@" ;;
      status) cmd_status "$@" ;;
      load) cmd_load "$@" ;;
      slot|slots) cmd_slot "$@" ;;
      heavy) cmd_heavy "$@" ;;
      *) usage >&2; exit 2 ;;
    esac
    """# + "\n"

    /// The Claude Code skill `claudedeck skill setup` installs (SKILL.md, without its hash line).
    public static let skill = #"""
    ---
    name: claudedeck
    description: Run and watch processes next to this ClaudeDeck session with the `claudedeck` command - open a terminal beside you for a dev server, a watcher or a long test run, type into it, read its screen, wait for it to finish, and notify or ask the user, or leave the owner a decision to make without waiting for it; add projects and start other Claude sessions; list, deploy and watch ServerPlan servers, containers and deployments; check the Mac's load and run heavy builds (xcodebuild, swift build, gradle, npm run build) through `claudedeck heavy` so they take turns. Use when the environment has CLAUDEDECK_SESSION set (you run inside ClaudeDeck) and a command should keep running or be visible to the user instead of blocking your Bash tool, or when work needs a new project, a parallel Claude session, a deploy or a heavy build.
    ---

    # claudedeck

    You are running inside ClaudeDeck, a Mac app that hosts Claude Code sessions and plain
    terminals side by side. `claudedeck` lets you use that from your Bash tool. It only works when
    `CLAUDEDECK_SESSION` is set; if `claudedeck` isn't on PATH, use `"$CLAUDEDECK_CLI"`.

    ## When to use it

    - A process must keep running (dev server, `--watch`, a simulator log): open it in a terminal
      beside you instead of backgrounding it in your Bash tool. The user sees it, and you can read it.
    - A long build or test run: open it, then `wait` for it with a timeout and `capture` the end.
    - You need the user: `notify` for something they should look at, `ask` for a question
      (it appears as a note beside your session; the answer comes back as a normal message).
    - To see what another session or terminal is doing: `list`, then `capture`.

    Don't use it for quick commands; run those directly.

    ## Commands

    ```sh
    claudedeck list [--json]                       # sessions and terminals: id, kind, state, pane
    claudedeck open [--split right|left|down|none] [--cwd DIR] [--name NAME] -- COMMAND
                                                   # prints the new terminal's id
    claudedeck send ID "TEXT" [--enter]            # type into a terminal you opened
    claudedeck send ID --fresh "TASK"              # new task: new session in ID's project, reports back
    claudedeck capture ID [--lines N] [--trim]     # screen + scrollback as text
    claudedeck wait ID [--timeout SECONDS]         # until the command finishes / Claude stops
    claudedeck notify "TEXT"
    claudedeck ask "QUESTION"                      # or: ask --agent NAME "QUESTION"
    ```

    ### Decisions for the owner (non-blocking)

    When a choice belongs to the owner (product direction, a trade-off, spending, anything you'd
    otherwise stop and ask about), ask with `decide` and **keep working** on what doesn't depend
    on it. It returns at once with an id; the owner answers on the Mac or the phone whenever they
    get to it, and **the answer arrives in this session as a normal message** starting with
    `[ClaudeDeck decision d_…]`.

    ```sh
    claudedeck decide "Önbellek için hangi veritabanı?" --options "Redis,SQLite,Hiçbiri" \
      --recommend Redis --context "Redis ayrı bir container ister; 1k rps altında SQLite yeter."
                                                   # prints d_1a2b3c4d5e
    claudedeck decision get d_1a2b3c4d5e           # "pending", "answered: Redis" or "cancelled: …"
    claudedeck decisions --pending                 # everything still waiting
    claudedeck decide "Önbellek için Redis mi, SQLite mı?" --options "Redis,SQLite" \
      --supersedes d_1a2b3c4d5e                    # replaces the old question (cancels it)
    claudedeck decision cancel d_1a2b3c4d5e --reason "artık gerekmiyor"
                                                   # withdraw one that's obsolete
    ```

    - **Write the question, the options and the context in Turkish**: the owner reads them.
      `decide` warns on stderr when the text doesn't look Turkish.
    - Don't wait, poll or sleep for the answer. Don't ask the same thing twice: `decisions` lists
      what's already waiting, and asking the same question again just prints the waiting one's id
      (with a note on stderr).
    - To change a question that's still waiting (new facts, other options), ask the new one with
      `--supersedes OLD_ID` instead of leaving both. When a question no longer matters (you found
      the answer, the plan changed), `decision cancel ID` it so the owner doesn't answer for
      nothing. Only the session that asked, or one that started it, may cancel (exit 4 `not_yours`).
    - The owner may also remove a question without answering; you then get a message
      `[ClaudeDeck decision d_…] The owner dismissed your question …`: don't wait for it.
    - The owner may change an answer later: `[ClaudeDeck decision d_…] The owner changed the answer
      to your question … (was: …)`. The newest answer counts; adjust what you did on the old one.
    - Give 2-5 short options and recommend one; put the facts the owner needs in `--context`.
      The owner may also answer in their own words.
    - Options are separated by commas; when one contains a comma, put one option per line
      instead: `--options $'Yes, behind a flag\nNo, ship it on'`.
    - At most 10 questions per 10 minutes per session (exit 4 `too_many`).

    `ID` is a full id from `list`, its first 8 characters, or `self`. Add `--json` for
    machine-readable output.

    ```sh
    claudedeck status ID                           # state, who started it, stall watch, simulators
    claudedeck usage [--project P]                 # each project's share of the 5-hour / weekly usage
    ```

    ### Simulators

    Only when the user turned on "Sessions may reserve simulators" (otherwise exit 4,
    `setting_off`). Use your own simulator instead of `booted` or a shared device name, so
    parallel sessions never drive the same one.

    ```sh
    udid=$(claudedeck sim acquire | head -1 | cut -d ' ' -f 1)   # booted iPhone 17 Pro of your own
    claudedeck sim acquire --device "iPad Pro 13-inch (M5)"      # another device type
    claudedeck sim acquire --duo          # just an iPhone Duo (add --device X for both)
    xcodebuild … -destination "id=$udid"                          # always by UDID
    claudedeck sim release [UDID]         # when done (also happens when your session ends)
    claudedeck sim list                   # who holds what
    ```

    - ClaudeDeck creates its own devices ("ClaudeDeck · iPhone 17 Pro · 1") and reuses free ones;
      the user's simulators are never handed out. At most 4 per session (exit 4 `too_many_simulators`).
    - Acquiring can take a minute or two (create + boot). `--json` gives `udid`, `name`, `runtime`,
      `slim`, `slim_profile`, `memory_bytes`. The name carries your project while you hold it
      ("ClaudeDeck · Wakeroo · iPhone Duo · 4"); always use the UDID.
    - Simulators are slimmed with simslim (about a quarter of the memory): only `store` (StoreKit,
      push) and `icloud` (Keychain) stay on. Apps with widgets/Live Activities or App Intents must
      list them in `simslim.json` at the repo root: `{"name":"wakeroo","except":["store","icloud","widgets","siri","family"]}`
      (`family` for Screen Time). `--keep family,health` adds categories for one acquire,
      `--plain` (`--full-slim`) keeps none for pixel checks, `--stock` skips simslim. If simslim is
      missing or fails, the device boots stock with a warning (`"slim":"unavailable"`).
    - `sim release` leaves the device slim; `--unslim` restores it to stock.
    - While the Mac is overloaded (`claudedeck load`), or once too many simulators are booted
      (4 by default, 6 when simslim slims them; Settings > Resources), `acquire` is refused with exit 4 (`overloaded`,
      `too_many_booted`). Reaching the cap doesn't make the Mac busy or overloaded; it only
      refuses more simulators. Release simulators as soon as you're done with them.

    ### Heavy work: the Mac's load and build slots

    Many sessions share one Mac. Thirty compiles and a dozen simulators at once make everything
    (ClaudeDeck too) crawl, so builds take turns:

    ```sh
    claudedeck load                       # ok | busy | overloaded, load, memory, sims, builds, slot holders, triggers
    claudedeck load --detail              # plus CPU and memory per session and per project
    claudedeck heavy -- xcodebuild -scheme App -destination "id=$udid" build
    claudedeck heavy -- swift build -c release
    claudedeck heavy --wait 600 -- ./gradlew assembleDebug    # give up after 10 minutes (exit 124)
    slot=$(claudedeck slot acquire build --wait 1800)         # by hand, around several commands
    claudedeck slot release build "$slot"
    ```

    - **Wrap every heavy command in `claudedeck heavy --`**: `xcodebuild`, `swift build`,
      `swift test`, `gradle`/`./gradlew`, `npm run build`, `cargo build`, `docker build`. It waits
      for one of the build slots (3 by default; one while the Mac is overloaded), runs the
      command, gives the slot back and exits with the command's code. Outside ClaudeDeck it just
      runs the command, so it's always safe to use.
    - Slots also go back when your session ends, or after 60 minutes (Settings > Resources).
    - `overloaded` means a real risk of the Mac freezing: critical memory pressure, swap growing
      fast under pressure, too many builds at once, an extreme load (10 x cores for 3 minutes) or
      process count (3,000) by default. `busy` (a high load average) is informational: nothing is
      held back. Work normally while busy.
    - Before starting heavy work, `claudedeck load`: when it says `overloaded`, put off builds and
      simulators, release simulators you're done with, and don't start new sessions.
    - While the Mac is overloaded, `claudedeck new` is refused (exit 4, `overloaded`); with
      `--queue` it waits in the queue and starts as soon as the Mac is no longer overloaded.
    - A message `[ClaudeDeck] Mac aşırı yüklü: …` typed to you between turns (once per overload)
      means the same: postpone heavy work (builds, simulators) and release finished simulators.

    ### Projects and Claude sessions

    Only when the user turned on "Sessions may add projects and start Claude sessions"
    (otherwise exit 4 with `setting_off`; don't retry).

    ```sh
    claudedeck projects [--json]                   # id, sessions, group, name, path
    claudedeck project add PATH [--name N] [--group G] [--create]
                                                   # prints the project id; already a project: same id, exit 0
    claudedeck new [--project ID|NAME|PATH] [--name N] [--prompt TEXT] [--worktree NAME]
                                                   # prints the new session's id (default: your project)
    ```

    ```sh
    claudedeck new --permission-mode acceptEdits --allow "Bash(npm test *)" --allow Edit \
      --model sonnet --effort high --skill review --prompt "the cart module"
    claudedeck new --queue --prompt "…"            # over a limit: prints q_…; `wait q_…` works
    claudedeck new --agent antigravity --prompt -  # an Antigravity (agy) session instead of Claude
    claudedeck new --agent codex --prompt -        # a Codex (ChatGPT) session instead of Claude
    claudedeck wait --all ID1 ID2 [--timeout S]    # or --any: the first one to stop
    claudedeck preset set self --permission-mode acceptEdits --allow "Bash(swift test *)"
    claudedeck preset set self --compact-at 90k     # live auto-compact earlier (off: never)
    claudedeck preset set self --mcp-only revenuecat,pencil   # only these MCP servers (off: all)
    claudedeck preset show [PROJECT] · preset clear PROJECT
    claudedeck queue list · queue show QID · queue cancel QID
    ```

    - `--permission-mode`: default, acceptEdits, plan, auto, dontAsk, manual; bypassPermissions
      only if the user allowed it (else exit 4 `bypass_off`; don't retry). `--allow` is a Claude
      Code tool rule, repeatable. A project's preset fills in what `new` doesn't give.
      Sessions started with a mode or rules may always run `claudedeck`.
    - `--skill NAME` starts the session with `/NAME` (the prompt becomes its arguments); the
      skill must exist (exit 5 `unknown_skill`).
    - `--create` makes the folder, only under the user's home folder.
    - `new` types `--prompt` once Claude is up. You may `send` to sessions you started, and
      `wait`/`capture` them like terminals.
    - Sessions you start don't stop at Claude Code's "do you trust this folder" question:
      ClaudeDeck trusts the folder first, if it's under the user's home (not a dot folder or
      ~/Library). Elsewhere the
      session waits for the user at that question: `capture` shows it; tell the user.
    - Limits: 5 new sessions per 10 minutes and 10 new projects per hour per session, 8
      started sessions running at once. Exit 4 (`too_many_…`) means wait; don't loop on it
      (`--queue` waits for you: the start happens once there's room).

    #### Renaming a project (coordinator projects only)

    ```sh
    claudedeck project rename PROJECT NEWNAME [--folder] [--json]
    ```

    - Only a session of a project the user marked "Coordinator project" (project menu) may do
      this; anyone else gets exit 4 `not_coordinator`. Don't ask the user to turn it on unless
      they asked you to rename projects.
    - Without `--folder` only the display name changes. With `--folder` the folder is renamed
      next to where it is (NEWNAME is a folder name, never a path), Claude's conversations of it
      and git worktrees follow, and so do ServerPlan's stored paths (`serverplan` in the answer:
      `relocated`, `nothing`, `not_supported` with the paths still pointing at the old folder,
      `serverplan_off` or `failed`). A ServerPlan problem never undoes the rename: tell the user.
    - Refused with exit 1 `sessions_running` (it lists ids and names) while any session or
      terminal of PROJECT runs, your own included: nothing changes. `exists`: the new folder
      name is taken.
    - The user gets a notification for each and can see them in the activity log. Start
      sessions only when parallel work really helps, and say why in the prompt.
    - If the user turned on the stall watch, a session you started that makes no progress for a
      while (or repeats the same error) may be nudged or restarted by ClaudeDeck; you get a
      one-line message about it between turns (unless the user turned that off), and
      `claudedeck status ID` shows the watch's state.

    \#(projectStatusSkill)

    \#(projectSharedSkill)

    \#(inboxSkill)

    \#(portfolioSkill)

    ### Closing sessions

    Only when the user turned on "Sessions may close sessions they started" (otherwise exit 4
    `close_off`; don't retry).

    ```sh
    claudedeck close ID [--force] [--remove|--keep] [--json]   # a session you started (or one they started)
    claudedeck close self [--force] [--remove|--keep]          # yourself, once this turn is over
    claudedeck remove ID [--json]                              # one of yours that has already stopped
    ```

    - Close a session you started once its work is done and you've read its result: it frees one
      of the 8 running slots (a queued `new --queue` starts in it). It ends like the user's End
      Session (an idle Claude gets `/exit`). Prints `closed` (`--json`:
      `{"closed":true,"id":…,"forced":false}`).
    - Removing: the user has many idle leftover sessions, so remove the sessions you no longer
      need once their work is merged and handed off (and `close self --remove` yourself when you
      are done). By default (the user's setting "Closed sessions are removed from the list") a
      close also removes the session from the list (`closed and removed`, `"removed":true`);
      `--remove` always does, `--keep` leaves it in the sidebar for the user to resume. Removing
      never deletes its Claude transcript, folder or work tree: the user can still reopen the
      conversation. `remove ID` is for one that has already stopped (exit 1 `still_running`:
      use `close ID --remove`).
    - Never sessions the user started (exit 4 `not_yours`). Claude busy: exit 1 `busy`; waiting on
      the user: exit 3 `blocked`; still there 15 s after `/exit`: exit 124 `still_running`. Use
      `--force` only when you mean to cut its work off.
    - `close self` returns at once (`closing: after this turn`) and the session ends when your
      turn is over; finish your reply first. If Claude sessions you started still run, a second
      line names them (`warning: …`; `--json`: `"runningChildren":[…]`). The close is in the activity log; the session that
      started you is told only if the user turned that on (a message between its turns).
    - Terminals you opened with `claudedeck open` are yours to close and remove too.

    ### Idle sessions: stop them, resume them later

    The user wants idle sessions stopped: a stopped session costs nothing, and it comes back
    with its whole conversation and the same id.

    ```sh
    claudedeck close ID --keep        # may be needed again: stays in the list, stopped
    claudedeck close ID --remove      # done (merged, handed off): leaves the list
    claudedeck close self --keep      # you wait on answers (decide) or on other sessions
    claudedeck resume ID [--prompt TEXT|-] [--queue] [--json]
    ```

    - `--keep` when you (or the session) will likely need it again: a lead waiting for the
      owner's decision, a worker you may send follow-ups to. `--remove` when its work is
      finished; it can still be resumed for 30 days if you turn out to need it.
    - `resume ID` (needs "Sessions may add projects and start Claude sessions", like `new`)
      restarts a stopped Claude session you started (or one they started) with
      `claude --resume`: same id, same conversation, so `send`, `wait` and `decide` answers
      keep working. A removed one is put back in the list first. `--prompt` is its first
      message; messages already queued for it follow, one per turn. Prints `resumed`
      (`--json`: `{"resumed":true,"id":…,"name":…,"restored":false}`).
    - It counts like `new`: the running cap, your rate limit and the Mac's load (exit 4
      `too_many_…`, `overloaded`); `--queue` waits for room and prints a queue id (`wait QID`).
      Exit 1 `running` when it already runs (just `send`); exit 1 `not_resumable` when its
      transcript, folder or project is gone (start a `new` one); exit 4 `not_yours` for sessions
      you didn't start (except a shared project's: see below; exit 4 `owner_stopped` when the
      owner stopped that one); exit 5 for an unknown id.
    - Usually you don't need `resume` at all: unless the user turned it off, `claudedeck send`
      to a stopped session that a session closed resumes it with your text as its first
      message (`resumed`, or `resume_queued` with a queue id when there's no room), and so does
      the owner's answer to its `claudedeck decide` question. So a lead can `decide`, then
      `close self --keep`, and continue when the answer comes. Sessions the user stopped
      themselves are never resumed that way (`send` gives exit 1 `not_running`). A session of a
      shared project resumes for anyone's `send`, not only the sessions that started it. So does
      one that stopped on a usage limit (its conversation ends on the limit message), whoever
      started it, unless the owner stopped it.
    - Reporting back: your `send` to the session that started you resumes it the same way if it
      closed itself (needs the user's "sessions may type into Claude", like any `send` to it).
      `resume` on it stays exit 4 `not_yours`: just `send`.

    ### Restarting terminals

    ```sh
    claudedeck restart ID [--json]   # stop its process, re-run its command in the same pane
    ```

    - Like the user's Restart Terminal: the old process is stopped and the terminal's command
      runs again in the same pane (never a new terminal). A stopped one is just started. Prints
      `restarted` or `started` (`--json`: `{"restarted":true,"id":…,"running":true}`). Then
      `claudedeck wait ID` / `capture ID` as usual.
    - Always for terminals you opened. The terminals with a startup command in your own project
      (e.g. "API · make run", the dev server you need restarted after a change) only when the
      user turned on "Sessions may restart command terminals in their own project" (otherwise
      exit 4 `restart_off`; don't retry); that setting also lets you `send … --enter` into them.
      Never other projects, plain terminals without a command, or Claude sessions you didn't
      start (exit 4 `not_yours`); a Claude session you started follows the close rules.
    - Exit 1 `read_only` when it runs in another app's session helper. Every restart is in the
      activity log.

    ### Compacting

    ```sh
    claudedeck compact [--json]        # yourself (same as compact self), once this turn is over
    claudedeck compact ID [--json]     # a Claude session you started (or one they started)
    ```

    - When your context is low, update docs/HANDOFF.md, then run `claudedeck compact`. It
      returns at once (`compacting after this turn`, `--json`:
      `{"compacting":true,"id":…,"pending":true}`) and `/compact` is typed once your turn is
      over; finish your reply first. HANDOFF.md is what you continue from afterwards.
    - A session you started: `/compact` is typed now when it's idle (`compacting`,
      `"pending":false`), or once its current turn is over when it's working (`compacting after
      its turn`). Waiting on a permission or a question: exit 3 `blocked`. `claudedeck wait ID`
      then waits for the compaction to finish.
    - Only Claude sessions (a terminal: exit 2 `not_claude`); never sessions the user started or
      other sessions started (exit 4 `not_yours`). Exit 1 `not_running`, `read_only` (another
      app's session helper) or `switching_account`. No setting needed; every compact is in the
      activity log. A deferred one is given up after 30 minutes.
    - Background agents aren't cut off: while the session has some running it answers `compact
      deferred: 2 agents running; …` (`--json`: `"waitingFor":[…]`) and compacts once they
      finish (other background work, e.g. a dev server: after at most 10 minutes).

    ### Remote Control (owner only)

    ```sh
    claudedeck remote-control off ID|self [--no-wait] [--json]   # one Claude session
    claudedeck remote-control off --all [--no-wait] [--json]     # every session that has it on
    ```

    - Claude Code's Remote Control lets claude.ai/code and the Claude app drive a session. Only
      the owner turns it off: this asks for it with a card in ClaudeDeck's Approvals (exit 75
      `pending approval a_…`; the command waits for the answer unless `--no-wait`, then
      `claudedeck approval wait ID`). Refused or unanswered: exit 4 `owner_refused` /
      `approval_expired`. Never retry a refusal; never turn it off another way.
    - Once approved, ClaudeDeck types `/remote-control` into each session after its turn and
      picks "Disconnect this session"; the result of each is in the activity log. A session that
      has it off already answers `already off` at once, without asking.
    - Unknown session: exit 5 `unknown_session`; a terminal: exit 2 `not_claude`.

    ### ServerPlan

    Only when the user turned on "Sessions may use ServerPlan" and set up ServerPlan in ClaudeDeck.
    ClaudeDeck makes the calls; you never need or see the ServerPlan token.

    ```sh
    claudedeck server list                         # servers
    claudedeck server projects                     # ServerPlan projects (not ClaudeDeck's)
    claudedeck server health SERVER
    claudedeck server containers SERVER
    claudedeck server logs SERVER CONTAINER [--tail N] [--follow] [--grep TEXT]
    claudedeck server deploy PROJECT [--server S] [--wait]   # prints the deployment id
    claudedeck server deploy-status ID [--wait]
    claudedeck server deployments [--project P]
    claudedeck server container SERVER CONTAINER status   # state, health, uptime, image, ports, domains, project
    claudedeck server container SERVER CONTAINER env      # its project's deploy env (secrets hidden)
    claudedeck server stats SERVER                 # CPU, memory, disk, load (and per container on newer panels)
    claudedeck server container SERVER CONTAINER start|stop|restart   # the user must approve
    claudedeck server features                     # which commands this panel offers
    ```

    For a misbehaving container: `container … status` first, then `logs … --tail 300 --grep error`
    (the filter applies to the fetched tail), then fix the code and deploy; restart only when a
    restart is the fix (the user approves it). Newer panels also offer `logs --since 10m`,
    `container … stats|inspect|recreate|pull|remove`, `disk SERVER` and `prune SERVER`
    (recreate, pull, remove and prune: the user approves; `server features` lists what this panel has).

    Rate limiting an app's API on Cloudflare (ServerPlan 1.5): `server ratelimit set HOST` limits
    `/init` to 20 requests per 10 s per IP (`--paths /init,/v1/*`, `--rate 100/1m`); `ratelimit show
    HOST` prints the zone's rule. Cloudflare Free allows one rule per zone, so replacing an existing
    rule, and `ratelimit clear HOST`, need the user's approval. Don't limit webhook paths
    (RevenueCat and Apple send from shared IPs; webhooks have their own auth).

    Newer panels (v1.1; see `server features`, otherwise exit 4 "ServerPlan doesn't offer this yet"):

    ```sh
    claudedeck server dirs                         # registered project dirs (projects live in these)
    claudedeck server scan DIR-ID|PATH             # (re)scan; with a project's PATH prints that project
    claudedeck server ports SERVER                 # used ports, suggested_port, free ports
    claudedeck server project show PROJECT
    claudedeck server project set PROJECT [--server S] [--port N] [--volume P] [--dockerfile P]
    claudedeck server env get PROJECT              # secrets are never shown
    claudedeck server env set PROJECT --from-file .env.production [--secret KEY]...
    printf 'API_KEY=%s\n' "$KEY" | claudedeck server env set PROJECT - --secret API_KEY
    claudedeck server dockerfile template PROJECT | dockerfile write PROJECT --from-file Dockerfile
    claudedeck server db create PROJECT            # PostgreSQL; writes DB_NAME/DB_HOST/DB_PORT to the env
    claudedeck server domain list [--server S]
    claudedeck server domain add PROJECT SUBDOMAIN BASE [--server S] [--port N] [--websocket]
    claudedeck server dns sync DOMAIN
    claudedeck server cloudflare | zone add example.com
    claudedeck server ns set DOMAIN                # Namecheap nameservers to Cloudflare's
    claudedeck server static add SERVER example.com            # root static site, SSL, clean URLs
    claudedeck server domain add --static SERVER docs example.com [--target /opt/static/DIR] [--no-clean-urls]
    claudedeck server sync DOMAIN FOLDER           # upload FOLDER (inside a registered dir) to the site
    claudedeck server env rescan PROJECT [--dry-run]   # import keys new in .env.example
    claudedeck server paths relocate OLD NEW [--dry-run]   # stored local paths under OLD (whole path components) → NEW; a real run: the user approves
    claudedeck server env rm PROJECT ENV_ID        # one row (ID column of env get); the user must approve
    claudedeck server project rm PROJECT           # decommission deletes (newer panels, admin token):
    claudedeck server domain rm DOMAIN             #   each one the user must approve, one call per target
    claudedeck server pg drop SERVER DB
    claudedeck server image rm SERVER NAME:TAG     # 409 while a container uses it (project rm: while domains link it)
    ```

    - A key set twice in the project env: the row updated last wins. Remove the stale copy with
      `env rm` (it says how many copies of that key remain).
    - A server-level `DATABASE_URL` is rewritten to the project's own database unless the project
      env (or, for local runs, the local env) sets `DATABASE_URL` itself.

    ServerPlan v1.2 (same gating; new token scopes `sql`, `sql_write`, `local`):

    ```sh
    claudedeck server sql PROJECT "select * from users limit 5" [--local]   # read-only, a table
    claudedeck server sql PROJECT "update …" --write   # the user must approve (database name)
    claudedeck server db clone-for-local PROJECT [--target NAME] --wait   # dev copy; only the LOCAL env's DB_NAME changes
    claudedeck server local-env set PROJECT --from-file .env.local      # overrides only local runs see
    claudedeck server local run PROJECT [--port N] [--no-cache] --wait  # Docker on the panel's machine; prints the URL
                                     # exit 1 + the panel's error when it failed/stopped (e.g. "Port N dolu: …": pick another --port)
    claudedeck server local logs PROJECT [--tail N] | local status PROJECT | local stop PROJECT
    claudedeck server git branches|pull PROJECT | refresh PROJECT | build PROJECT [--no-cache]
    claudedeck server git push PROJECT | git switch PROJECT BRANCH        # the user must approve
    claudedeck server pull-deploy PROJECT [--wait]   # git pull, then deploy (prints the deployment id)
    claudedeck server diagnose PROJECT               # checks; diagnose fix PROJECT ACTION (user approves)
    claudedeck server deploy-cancel DEPLOYMENT       # the user must approve
    claudedeck server domain set DOMAIN --port N | domain apply|nginx|purge DOMAIN
    claudedeck server cloudflare purge|ssl|ssl-full example.com
    claudedeck server pg databases|users SERVER | pg user-add SERVER USER PROJECT | pg grant SERVER USER DB [--revoke]
    claudedeck server pg clone SERVER DB TARGET [--project P]   # with --project: P's DEPLOY DB_NAME switches to TARGET
    claudedeck server server-env get|set SERVER …    # admin tokens only
    ```

    - Try a change locally first: `db clone-for-local`, `local run --wait`, `sql --local`, then deploy.
    - `sql` runs one statement. Never `--write` on the deploy database unless the user asked for it.

    ServerPlan v1.3 / v1.4 (domains and the Namecheap balance; `server features` says which):

    ```sh
    claudedeck server domain check example.com     # available? price, renewal, the balance, may an agent buy it
    claudedeck server domain buy example.com --approval d_…   # only after the owner said yes in claudedeck decide
    claudedeck server balance [--refresh]          # Namecheap balance: available, account, threshold, LOW
    ```

    A server command the owner must approve (a ServerPlan gate, every purchase) doesn't block on a
    2-minute window any more: the owner has up to 24 hours (their setting). The command prints
    "waiting for the owner to approve a_…" and keeps waiting; with `--no-wait` it prints
    `pending approval a_…` and exits 75 at once. Either way ClaudeDeck runs it itself once approved
    and queues "[ClaudeDeck approval a_…] Owner approved: … → result" (or refused / expired) for
    you, so you can move on and come back to it:

    ```sh
    claudedeck server container web api restart --no-wait   # exit 75: pending approval a_…
    claudedeck approval status a_…    # pending (time left) / approved → result / refused / expired
    claudedeck approval wait a_… --timeout 600   # its answer and exit code; 75 if still pending
    claudedeck approval cancel a_…    # withdraw it
    ```

    - "purchase: not allowed: bakiye yetersiz" means the balance doesn't cover the first year:
      tell the owner to top up (Namecheap › Billing › Add Funds); don't try `domain buy`.

    - The port is the container's internal port (Traefik routes the domain to it). Only
      PostgreSQL databases.
    - An existing database, domain or Dockerfile is an error (`conflict`), never overwritten.

    - `deploy` starts without asking (`--wait` streams the log; exit 0 success, 1 failed with the
      error and the log). Container stop/start/restart, replacing a DNS record and changing
      custom nameservers wait for the user's answer in ClaudeDeck (up to 2 minutes); exit 4 if
      they refuse. Don't retry a refusal.
    - Pass secrets with `env set --from-file` or stdin (`-`), never as `KEY=value` arguments.
    - `--json` passes ServerPlan's answer through.

    ## Exit codes

    | Code | Meaning |
    |---|---|
    | 0 | OK; for `wait`: the command exited 0, or the Claude session is idle |
    | 1 | `wait`: the command failed (its code is printed); otherwise an error |
    | 2 | Bad arguments, or not inside a ClaudeDeck session |
    | 3 | `wait`: the Claude session needs the user (permission or question) |
    | 4 | Refused: not allowed, the setting is off, a rate limit, or the user said no |
    | 5 | Unknown id, project, server or deployment |
    | 6 | `wait`: the Claude session stopped on its usage limit and waits for the reset |
    | 7 | `send --enter` into a Claude session: typed, but after 12 s its transcript doesn't record it, it isn't in its prompt box, and the session moved on. It may be lost: check before resending |
    | 8 | Unauthorized (HTTP 401): ClaudeDeck doesn't know this token. Its session was removed, or the session has had 5 newer tokens used since, or the token is from before ClaudeDeck 0.6.111. A script that outlives its session should report it, not retry |
    | 124 | `wait` timed out; the process is still running. `heavy`, `slot acquire --wait`: no build slot in time |

    ## Claude accounts and usage limits

    The owner may have several Claude accounts (Settings > Accounts). When a session hits its
    plan's usage limit, ClaudeDeck can end it and resume the same conversation (same session id,
    folder, options and pane) on another account, then type
    `[ClaudeDeck] Account switched after a usage limit. Continue exactly where you left off: ...`.
    An idle session on a used-up account may also be moved silently before its next message;
    its background tasks (`run_in_background` shells, agents) end with the move, so a session
    waiting on one should not rely on it across a limit. Nothing else to do for you except one
    habit: **keep your durable state in files** -
    `docs/AGENDA.md` (what's done, what's next) and `HANDOFF.md` for anything mid-flight - so a
    resumed session (or another one) can pick up from them.

    ```sh
    claudedeck account list [--json]          # name, 5h %, weekly %, limited, reset, priority, active/current; text adds the Antigravity quota
    claudedeck account current                # this session's account
    claudedeck account switch [--to NAME]     # move yourself now (you end and resume there)
    claudedeck new --account NAME|auto ...    # start a session on an account (auto: first with room)
    claudedeck account reserve [--main NAME] [--at 90|off] [--projects AppFactory,...]   # show / set the main account's reserve
    ```

    - The reserved projects (default AppFactory) always run on the main account (default: the
      default account). Past its reserve (default 90%, 5-hour or weekly) every other session
      leaves it at its next message and new sessions start elsewhere, while another account has room.

    - In `list --json`, a Claude session at its limit has state `limit_reached` (and
      `limit_resets_at`), or `switching_account` while it moves. `wait` exits 6 only for
      `limit_reached`; a session that is moving keeps counting as running.
    - Don't `account switch` in a loop; if it says `no_account`, every account is at its limit and
      the session continues on its own when one resets.

    ## Rules

    - You can type only into terminals you opened (or plain terminals in a pane beside you).
    - Text you `send` to another Claude session becomes a note for the user unless the user allowed
      sessions to type into Claude; the output says `note` or `claude`. Don't retry to force it.
    - A terminal you opened can list, capture, wait and notify, but not open or send.
    - Panes sit side by side (at most four); `down` is placed like `right`. If there's no room, the
      terminal still starts and is listed in the sidebar (`"shown": false`).
    - Leave long-running terminals you opened for the user unless they ask you to stop them; stop a
      dev server with `claudedeck send ID $'\003'` (Ctrl+C) when you're done with it.

    ## Examples

    ```sh
    # Dev server beside you, then check it came up
    id=$(claudedeck open --name "web dev" -- npm run dev)
    sleep 5; claudedeck capture "$id" --lines 20 --trim

    # Tests in their own terminal; exit code tells finished / failed / timeout
    id=$(claudedeck open --split down -- swift test)
    claudedeck wait "$id" --timeout 900; echo "wait: $?"
    claudedeck capture "$id" --lines 40 --trim

    # Re-run in the same terminal
    claudedeck send "$id" "swift test --filter CartTests" --enter
    claudedeck wait "$id" --timeout 600

    # A second Claude session on another part of the work, then its result
    sid=$(claudedeck new --name "api tests" --worktree api-tests --prompt "Add tests for the cart API; commit them.")
    claudedeck wait "$sid" --timeout 1800; claudedeck capture "$sid" --lines 40 --trim
    ```

    ## How to ship a new service

    1. `claudedeck projects` - is it already a ClaudeDeck project?
    2. `claudedeck project add ~/Projects/new-api --create --group Services` - prints its id.
    3. `claudedeck new --project new-api --prompt "Scaffold the service: …"`, then
       `claudedeck wait ID` until it's done.
    4. `claudedeck server deploy new-api --wait` - exit 0 when it's live.
    5. `claudedeck server deploy-status DEPLOYMENT` later, or `server logs SERVER CONTAINER --tail 100`.

    ## New service on a server (ServerPlan v1.1)

    1. `claudedeck server dirs` - create the folder inside a registered dir
       (`claudedeck project add DIR/new-api --create`), then `claudedeck server scan DIR/new-api`:
       it prints the ServerPlan project.
    2. `claudedeck server ports SERVER` - build the service for its `suggested` port, then
       `claudedeck server project set PROJECT --server SERVER --port PORT`.
    3. `claudedeck server db create PROJECT` if it needs PostgreSQL.
    4. `claudedeck server env set PROJECT --from-file .env.production --secret API_KEY`.
    5. `claudedeck server domain add PROJECT api example.com` (the Cloudflare zone and A record
       are created automatically).
    6. For a fresh domain: `claudedeck server ns set api.example.com`.
    7. `claudedeck server deploy PROJECT --wait`.

    ## Static site (ServerPlan v1.1)

    No container: nginx serves the files (SSL and clean URLs on; the Cloudflare A record is
    created). None of these needs the user's approval.

    1. `claudedeck server static add SERVER example.com` for the root site, or
       `claudedeck server domain add --static SERVER docs example.com` for a subdomain
       (files in `/opt/static/docs-example-com` unless `--target` says otherwise).
    2. Build into a folder inside the project, e.g. `dist` (the project must be in a registered
       dir: `claudedeck server dirs`).
    3. `claudedeck server sync docs.example.com PROJECT/dist` - uploads it; run again after each build.
    4. For a fresh domain: `claudedeck server ns set docs.example.com`.
    """#
}
