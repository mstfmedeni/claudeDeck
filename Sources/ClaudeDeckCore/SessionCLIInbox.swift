import Foundation

/// `claudedeck inbox post|list|get|done|mirror`: the routes and the script's part (interpolated
/// into `SessionCLI.script` and `SessionCLI.skill`). The model is in OwnerInbox.swift.
extension SessionCLI {
    /// `/v1/cli/inbox…`; nil for every other path.
    static func inboxMatch(method: String, rest: [String]) -> Match? {
        guard rest.first == "inbox" else { return nil }
        func expect(_ wanted: String, _ route: Route) -> Match { method == wanted ? .route(route) : .methodNotAllowed }
        switch rest.count {
        case 1: return method == "POST" ? .route(.inboxPost) : expect("GET", .inboxList)
        case 2 where rest[1] == "mirror": return method == "POST" || method == "GET" ? .route(.inboxMirror) : .methodNotAllowed
        case 2: return expect("GET", .inboxGet(AgentHTTP.percentDecode(rest[1])))
        case 3 where rest[2] == "done": return expect("POST", .inboxDone(AgentHTTP.percentDecode(rest[1])))
        default: return .notFound
        }
    }

    /// `inbox list` from the route's form: project (empty: all), unread, needs-action, all.
    public static func inboxListFilter(_ form: [String: String]) -> (project: String?, unread: Bool, needsAction: Bool, all: Bool) {
        let project = (form["project"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (project.isEmpty ? nil : project, form["unread"] == "1", form["needs_action"] == "1", form["all"] == "1")
    }

    // MARK: The script's part

    /// Lines of `claudedeck help`.
    static let inboxUsage = #"""
    Owner inbox (messages for the owner, kept in ClaudeDeck's Owner Inbox). Write it in Turkish:
      claudedeck inbox post --title TEXT [--project NAME] [--needs-action] [--ref ID] [--body TEXT|-] [--json]
          Leaves the owner a message (a summary, commands to run, a draft, an approval to give)
          and returns at once with its id (m_...). --body - reads markdown from stdin (at most
          64 KB). --needs-action: he must do or answer something (a notification too).
          --ref: a decision (d_...) or another message (m_...) it is about. --project: id, name
          or path (default: this session's). His reply comes later as a message starting with
          [Owner reply to m_... "TITLE"].
      claudedeck inbox list [--project NAME] [--unread] [--needs-action] [--all] [--json]
          Messages not done yet, newest first (--all: done ones too).
      claudedeck inbox get ID [--json]
          One message with its thread (the owner's replies and the answers) and its
          follow-ups (posts with --ref to it).
      claudedeck inbox done ID [--json]
          Marks it done (the matter is closed).
      claudedeck inbox mirror on|off|status [--json]
          Mirror this session's answers to the turns the owner typed into the inbox.
    """#

    /// The shell function behind `claudedeck inbox …`.
    static let inboxScript = #"""
    # check_inbox_id ID COMMAND: an m_ id, letters and digits only.
    check_inbox_id() {
      [ -n "$1" ] || die "$2: which one? See claudedeck inbox list."
      case "$1" in m_*) ;; *) die "$2: not a message id: $1 (they start with m_)" ;; esac
      case "$1" in *[!A-Za-z0-9_]*) die "$2: not a message id: $1" ;; esac
    }

    cmd_inbox() {
      sub=${1:-}
      case "$sub" in
        post|list|get|done|mirror) shift ;;
        *) die "inbox: try claudedeck inbox post --title TEXT, inbox list, inbox get ID, inbox done ID or inbox mirror on|off" ;;
      esac
      title=""; have_title=0; project=""; needs=0; ref=""; body=""; unread=0; all=0; id=""; mode=""
      while [ $# -gt 0 ]; do
        case "$sub:$1" in
          *:--json) json=1 ;;
          post:--title) [ $# -ge 2 ] || die "inbox post: --title needs text"; title=$2; have_title=1; shift ;;
          post:--title=*) title=${1#*=}; have_title=1 ;;
          post:--body) [ $# -ge 2 ] || die "inbox post: --body needs text (- reads stdin)"; body=$2; shift ;;
          post:--body=*) body=${1#*=} ;;
          post:--ref) [ $# -ge 2 ] || die "inbox post: --ref needs a d_ or m_ id"; ref=$2; shift ;;
          post:--ref=*) ref=${1#*=} ;;
          post:--needs-action|list:--needs-action) needs=1 ;;
          post:--project|list:--project) [ $# -ge 2 ] || die "inbox $sub: --project needs an id, name or path"; project=$2; shift ;;
          post:--project=*|list:--project=*) project=${1#*=} ;;
          list:--unread) unread=1 ;;
          list:--all) all=1 ;;
          *:-*) die "inbox $sub: unknown option $1" ;;
          get:*|done:*) [ -z "$id" ] || die "inbox $sub: one ID only"; id=$1 ;;
          mirror:*) [ -z "$mode" ] || die "inbox mirror: on, off or status"; mode=$1 ;;
          *) die "inbox $sub: unexpected $1" ;;
        esac
        shift
      done
      case "$sub" in
        post)
          [ "$have_title" = 1 ] && [ -n "$title" ] || die "inbox post: --title is required"
          case "$ref" in ""|d_*|m_*) ;; *) die "inbox post: --ref takes a d_ or m_ id" ;; esac
          [ "$body" = "-" ] && body=$(cat)
          case "$project" in /*|./*|../*) project=$(abs_path "$project") ;; esac
          need_session
          call /inbox --data-urlencode "title=$title" --data-urlencode "body=$body" --data-urlencode "project=$project" \
            --data-urlencode "needs_action=$needs" --data-urlencode "ref=$ref" --data-urlencode "format=$(fmt)" ;;
        list)
          need_session
          call /inbox -G --data-urlencode "project=$project" --data-urlencode "unread=$unread" \
            --data-urlencode "needs_action=$needs" --data-urlencode "all=$all" --data-urlencode "format=$(fmt)" ;;
        get)
          check_inbox_id "$id" "inbox get"
          need_session
          call "/inbox/$id" -G --data-urlencode "format=$(fmt)" ;;
        done)
          check_inbox_id "$id" "inbox done"
          need_session
          call "/inbox/$id/done" --data-urlencode "format=$(fmt)" ;;
        mirror)
          case "${mode:-status}" in
            on) need_session; call /inbox/mirror --data-urlencode "on=1" --data-urlencode "format=$(fmt)" ;;
            off) need_session; call /inbox/mirror --data-urlencode "on=0" --data-urlencode "format=$(fmt)" ;;
            status) need_session; call /inbox/mirror -G --data-urlencode "format=$(fmt)" ;;
            *) die "inbox mirror: on, off or status" ;;
          esac ;;
      esac
      finish
    }
    """#

    /// The skill's section.
    static let inboxSkill = #"""
    ### Owner inbox

    Anything the owner should read later and not lose in the terminal's scrollback goes to his
    Owner Inbox: a status summary, commands he has to run (deploys, migrations), an approval to
    give, a draft to review. **Write it in Turkish.** It returns at once; keep working.

    ```sh
    claudedeck inbox post --title "Sürüm 1.2 hazır" --body - < notes.md   # markdown; code blocks get a copy button
    claudedeck inbox post --title "Mağaza metni onayı" --needs-action --ref d_1a2b3c4d5e --body "…"
    claudedeck inbox list --needs-action      # what still waits on him
    claudedeck inbox get m_0123456789         # one message and its thread
    claudedeck inbox done m_0123456789        # the matter is closed
    ```

    - `--needs-action` only when he must do or answer something (it notifies him); plain
      reports without it. `--ref` links a decision (`d_…`), an approval (`a_…`) or an earlier
      message; a post with `--ref m_…` shows as a follow-up of that message.
    - A needs-action post about a decision or approval closes itself once the owner answers,
      approves or refuses it (with `--ref`, or posted by you within 10 minutes of asking).
    - A command he should run in this session goes in its own code block, each line starting
      with `! ` (or a block marked ```run): he gets "Run in <session>", which types it into this
      session as his own turn after he confirms it. The whole body is shown.
    - His reply comes as your next message: `[Owner reply to m_… "Title"]` then his text; his
      own new messages start with `[Owner message m_…]`. Your answer to such a turn is shown to
      him under that message, so answer it directly.
    - `claudedeck notify` and `claudedeck ask` show up in the inbox as well; a question with
      options still goes through `decide`.
    """#
}
