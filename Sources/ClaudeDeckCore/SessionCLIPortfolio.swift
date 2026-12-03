import Foundation

/// `claudedeck app set|get|list|note|wait …`: the routes, the parsing, the text answers and the
/// script's part (interpolated into `SessionCLI.script` and `SessionCLI.skill`). The model is in
/// Portfolio.swift.
extension SessionCLI {
    /// `/v1/cli/apps…` and `/v1/cli/waits…`; nil for every other path.
    static func portfolioMatch(method: String, rest: [String]) -> Match? {
        func expect(_ wanted: String, _ route: Route) -> Match { method == wanted ? .route(route) : .methodNotAllowed }
        switch rest.first {
        case "apps":
            switch rest.count {
            case 1: return expect("GET", .appList)
            case 2:
                let ref = AgentHTTP.percentDecode(rest[1])
                return method == "POST" ? .route(.appSet(ref)) : expect("GET", .appGet(ref))
            case 3 where rest[2] == "note": return expect("POST", .appNote(AgentHTTP.percentDecode(rest[1])))
            case 3 where rest[2] == "waits": return expect("POST", .appWaitAdd(AgentHTTP.percentDecode(rest[1])))
            default: return .notFound
            }
        case "waits":
            switch rest.count {
            case 1: return expect("GET", .appWaitList)
            case 3 where rest[2] == "done": return expect("POST", .appWaitDone(AgentHTTP.percentDecode(rest[1])))
            default: return .notFound
            }
        default: return nil
        }
    }

    // MARK: Parsing

    /// A form value made one line and trimmed (nil: empty).
    static func portfolioLine(_ text: String) -> String? {
        let line = OwnerInbox.oneLine(text)
        return line.isEmpty ? nil : line
    }

    /// `app set`'s form: only the keys present change; an empty value clears the field.
    /// Refusals: `bad_stage`, `bad_downloads`, `too_long`, `nothing_to_set`.
    public static func portfolioUpdate(_ form: [String: String]) -> Result<PortfolioUpdate, InboxRefusal> {
        var update = PortfolioUpdate()
        func text(_ key: String, max: Int) -> Result<String??, InboxRefusal> {
            guard let raw = form[key] else { return .success(nil) }
            let line = portfolioLine(raw)
            if let line, line.count > max { return .failure(.init("too_long")) }
            return .success(.some(line))
        }
        do {
            update.description = try text("description", max: Portfolio.maxDescription).get()
            update.store = try text("store", max: Portfolio.maxStore).get()
            update.version = try text("version", max: Portfolio.maxVersion).get()
            update.revenue = try text("revenue", max: Portfolio.maxRevenue).get()
            update.metricsPeriod = try text("metrics_period", max: Portfolio.maxPeriod).get()
        } catch let refusal as InboxRefusal {
            return .failure(refusal)
        } catch {
            return .failure(.init("bad_request"))
        }
        if let raw = form["stage"] {
            let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if value.isEmpty {
                update.stage = .some(nil)
            } else {
                guard let stage = AppStage(rawValue: value) else { return .failure(.init("bad_stage")) }
                update.stage = .some(stage)
            }
        }
        if let raw = form["downloads"] {
            let value = raw.trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                update.downloads = .some(nil)
            } else {
                guard let number = Int(value), number >= 0 else { return .failure(.init("bad_downloads")) }
                update.downloads = .some(number)
            }
        }
        return update.isEmpty ? .failure(.init("nothing_to_set")) : .success(update)
    }

    /// `app wait add`'s form. Refusals: `bad_party`, `bad_request` (no text), `too_long`,
    /// `bad_ref`, `ref_required` (a wait on the owner without a decision or message to open), `bad_since`.
    public static func portfolioWait(_ form: [String: String], by who: String?, now: Date = Date(),
                                     calendar: Calendar = .current) -> Result<PortfolioWait, InboxRefusal> {
        guard let party = WaitParty(rawValue: (form["on"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()) else {
            return .failure(.init("bad_party"))
        }
        guard let text = portfolioLine(form["text"] ?? "") else { return .failure(.init("bad_request")) }
        guard text.count <= Portfolio.maxWaitText else { return .failure(.init("too_long")) }
        let ref = (form["ref"] ?? "").trimmingCharacters(in: .whitespaces)
        if !ref.isEmpty, !Portfolio.isValidRef(ref) { return .failure(.init("bad_ref")) }
        // The owner opens what waits on him from the Portfolio: it needs something to open.
        if party == .owner, ref.isEmpty { return .failure(.init("ref_required")) }
        var since = now
        let sinceText = (form["since"] ?? "").trimmingCharacters(in: .whitespaces)
        if !sinceText.isEmpty {
            guard let day = Portfolio.parseDay(sinceText, calendar: calendar), day <= now else { return .failure(.init("bad_since")) }
            since = day
        }
        return .success(PortfolioWait(on: party, text: text, ref: ref.isEmpty ? nil : ref, since: since, createdAt: now, createdBy: who))
    }

    /// The refusal's message (printed after the code).
    public static func portfolioRefusal(_ refusal: InboxRefusal) -> AgentHTTPResponse {
        let message = switch refusal.code {
        case "bad_stage": "--stage is dev, review, live, paused or stopped"
        case "bad_downloads": "--downloads takes a whole number"
        case "bad_party": "--on is owner, apple, supplier or agent"
        case "bad_since": "--since takes a past day as YYYY-MM-DD"
        case "bad_ref": "--ref takes a decision d_... or a message m_... id"
        case "ref_required": "--on owner needs --ref: first ask with claudedeck decide (an approval) or claudedeck inbox post --needs-action (anything else), then pass its d_... or m_... id"
        case "bad_request": "--text is empty"
        case "nothing_to_set": "give at least one of --description, --stage, --store, --version, --downloads, --revenue, --metrics-period"
        case "too_long": "too long (description 300, store 80, version, revenue and period 40, wait text 500 characters)"
        default: refusal.code
        }
        return failure(400, refusal.code, message: message, exit: .usage)
    }

    /// Projects whose name is close to `ref` (contains it, starts alike, or a few edits away),
    /// the closest first, at most `limit`.
    public static func closeProjectNames(_ ref: String, names: [String], limit: Int = 5) -> [String] {
        let query = ref.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        var scored: [(name: String, score: Int)] = []
        for name in names {
            let lower = name.lowercased()
            let distance = editDistance(query, lower)
            var score = Int.max
            if lower.contains(query) || query.contains(lower) { score = 0 }
            else if lower.hasPrefix(String(query.prefix(3))) { score = 1 + distance }
            else if distance <= max(2, query.count / 3) { score = 2 + distance }
            if score < Int.max { scored.append((name, score)) }
        }
        return scored.sorted { $0.score == $1.score ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.score < $1.score }
            .prefix(limit).map(\.name)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// Writing another project's card or waits without the coordinator switch (`403 not_your_project`).
    public static let notYourApp = failure(403, "not_your_project",
                                           message: "a session writes its own project's app card and waits (a coordinator project's sessions write any)",
                                           exit: .refused)

    /// `404 unknown_project` naming the close matches (no quotes or slashes: the script reads
    /// the message with a simple pattern).
    public static func unknownAppProject(_ ref: String, names: [String]) -> AgentHTTPResponse {
        let close = closeProjectNames(ref, names: names)
        let clean = ref.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "")
        var message = "no project matches \(clean)"
        if !close.isEmpty { message += "; did you mean: " + close.map { $0.replacingOccurrences(of: "\"", with: "'") }.joined(separator: ", ") }
        return failure(404, "unknown_project", message: message.replacingOccurrences(of: "/", with: " "), exit: .unknown)
    }

    // MARK: The script's part

    /// Lines of `claudedeck help`.
    static let portfolioUsage = #"""
    Portfolio (an app's card in ClaudeDeck's Portföy: what it is for, where it stands, what it waits on):
      claudedeck app set PROJECT [--description TEXT] [--stage dev|review|live|paused|stopped]
                     [--store TEXT] [--version TEXT] [--downloads N] [--revenue TEXT]
                     [--metrics-period TEXT] [--json]
          Only the fields given change (an empty value clears one). --description: one line,
          what the app does. --downloads / --revenue: the last 28 days unless --metrics-period
          says otherwise. PROJECT: an id, a name, a path or self.
      claudedeck app get PROJECT [--json]
      claudedeck app list [--json]
          Every app card (projects in the Apps group and those with app data).
      claudedeck app note PROJECT TEXT|- [--append] [--json]
          Replaces the app's notes (- reads stdin); --append adds a line. Text starting with -
          goes after --.
      claudedeck app wait add PROJECT --on owner|apple|supplier|agent --text TEXT [--ref d_x|m_x]
                     [--since YYYY-MM-DD] [--json]
          Something the app waits on; prints its id (w_...). --on owner counts in the owner's
          "Seni bekleyenler" and his daily reminder, and needs --ref (what he opens there; post
          it first). --ref: the decision or inbox message it is about; the wait closes itself when that decision is answered (or cancelled) or that
          message is marked done.
      claudedeck app wait done ID [--json]
      claudedeck app wait list [PROJECT] [--on owner|apple|supplier|agent] [--json]
          Open waits, oldest first.
    """#

    /// The shell functions behind `claudedeck app …`.
    static let portfolioScript = #"""
    cmd_app() {
      sub=${1:-}
      case "$sub" in
        set|note|list|get|wait) shift ;;
        *) die "app: try claudedeck app list, app get PROJECT, app set PROJECT --stage live, app note PROJECT TEXT, or app wait add|done|list" ;;
      esac
      if [ "$sub" = wait ]; then cmd_app_wait "$@"; return; fi
      cmd="app $sub"; project=""; text=""; have_text=0; append=0
      description=""; stage=""; store=""; version=""; downloads=""; revenue=""; period=""
      h_description=0; h_stage=0; h_store=0; h_version=0; h_downloads=0; h_revenue=0; h_period=0
      while [ $# -gt 0 ]; do
        case "$sub:$1" in
          *:--json) json=1 ;;
          set:--description) [ $# -ge 2 ] || die "$cmd: --description needs text"; description=$2; h_description=1; shift ;;
          set:--description=*) description=${1#*=}; h_description=1 ;;
          set:--stage) [ $# -ge 2 ] || die "$cmd: --stage needs dev, review, live, paused or stopped"; stage=$2; h_stage=1; shift ;;
          set:--stage=*) stage=${1#*=}; h_stage=1 ;;
          set:--store) [ $# -ge 2 ] || die "$cmd: --store needs text"; store=$2; h_store=1; shift ;;
          set:--store=*) store=${1#*=}; h_store=1 ;;
          set:--version) [ $# -ge 2 ] || die "$cmd: --version needs text"; version=$2; h_version=1; shift ;;
          set:--version=*) version=${1#*=}; h_version=1 ;;
          set:--downloads) [ $# -ge 2 ] || die "$cmd: --downloads needs a number"; downloads=$2; h_downloads=1; shift ;;
          set:--downloads=*) downloads=${1#*=}; h_downloads=1 ;;
          set:--revenue) [ $# -ge 2 ] || die "$cmd: --revenue needs text"; revenue=$2; h_revenue=1; shift ;;
          set:--revenue=*) revenue=${1#*=}; h_revenue=1 ;;
          set:--metrics-period) [ $# -ge 2 ] || die "$cmd: --metrics-period needs text"; period=$2; h_period=1; shift ;;
          set:--metrics-period=*) period=${1#*=}; h_period=1 ;;
          note:--append) append=1 ;;
          *:--)
            shift
            while [ $# -gt 0 ]; do
              if [ -z "$project" ]; then project=$1
              elif [ "$sub" = note ] && [ "$have_text" = 0 ]; then text=$1; have_text=1
              else die "$cmd: unexpected $1"; fi
              shift
            done
            break ;;
          *:-?*) die "$cmd: unknown option $1" ;;
          *)
            if [ -z "$project" ]; then project=$1
            elif [ "$sub" = note ] && [ "$have_text" = 0 ]; then text=$1; have_text=1
            else die "$cmd: unexpected $1"; fi ;;
        esac
        shift
      done
      case "$sub" in
        list)
          [ -z "$project" ] || die "app list: no PROJECT (app get PROJECT shows one)"
          need_session
          call /apps -G --data-urlencode "format=$(fmt)" ;;
        get)
          [ -n "$project" ] || die "app get: which project? (an id, a name, a path or self)"
          need_session
          call "/apps/$(project_ref "$project")" -G --data-urlencode "format=$(fmt)" ;;
        set)
          [ -n "$project" ] || die "app set: which project? (an id, a name, a path or self)"
          case "$stage" in ""|dev|review|live|paused|stopped) ;; *) die "app set: --stage is dev, review, live, paused or stopped" ;; esac
          case "$downloads" in *[!0-9]*) die "app set: --downloads takes a whole number" ;; esac
          ref=$(project_ref "$project")
          set -- --data-urlencode "format=$(fmt)"
          if [ "$h_description" = 1 ]; then set -- "$@" --data-urlencode "description=$description"; fi
          if [ "$h_stage" = 1 ]; then set -- "$@" --data-urlencode "stage=$stage"; fi
          if [ "$h_store" = 1 ]; then set -- "$@" --data-urlencode "store=$store"; fi
          if [ "$h_version" = 1 ]; then set -- "$@" --data-urlencode "version=$version"; fi
          if [ "$h_downloads" = 1 ]; then set -- "$@" --data-urlencode "downloads=$downloads"; fi
          if [ "$h_revenue" = 1 ]; then set -- "$@" --data-urlencode "revenue=$revenue"; fi
          if [ "$h_period" = 1 ]; then set -- "$@" --data-urlencode "metrics_period=$period"; fi
          [ $# -gt 2 ] || die "app set: nothing to set (--description, --stage, --store, --version, --downloads, --revenue, --metrics-period)"
          need_session
          call "/apps/$ref" "$@" ;;
        note)
          [ -n "$project" ] && [ "$have_text" = 1 ] || die "app note: PROJECT TEXT (- reads stdin; --append adds a line)"
          [ "$text" = "-" ] && text=$(cat)
          need_session
          call "/apps/$(project_ref "$project")/note" --data-urlencode "text=$text" --data-urlencode "append=$append" \
            --data-urlencode "format=$(fmt)" ;;
      esac
      finish
    }

    cmd_app_wait() {
      wsub=${1:-}
      case "$wsub" in
        add|done|list) shift ;;
        *) die "app wait: try app wait add PROJECT --on owner|apple|supplier|agent --text TEXT, app wait done ID, or app wait list [PROJECT]" ;;
      esac
      cmd="app wait $wsub"; project=""; on=""; text=""; have_text=0; ref=""; since=""; id=""
      while [ $# -gt 0 ]; do
        case "$wsub:$1" in
          *:--json) json=1 ;;
          add:--on|list:--on) [ $# -ge 2 ] || die "$cmd: --on needs owner, apple, supplier or agent"; on=$2; shift ;;
          add:--on=*|list:--on=*) on=${1#*=} ;;
          add:--text) [ $# -ge 2 ] || die "$cmd: --text needs text (- reads stdin)"; text=$2; have_text=1; shift ;;
          add:--text=*) text=${1#*=}; have_text=1 ;;
          add:--ref) [ $# -ge 2 ] || die "$cmd: --ref needs a d_ or m_ id"; ref=$2; shift ;;
          add:--ref=*) ref=${1#*=} ;;
          add:--since) [ $# -ge 2 ] || die "$cmd: --since needs a day (YYYY-MM-DD)"; since=$2; shift ;;
          add:--since=*) since=${1#*=} ;;
          *:-?*) die "$cmd: unknown option $1" ;;
          done:*) [ -z "$id" ] || die "$cmd: one ID only"; id=$1 ;;
          *) [ -z "$project" ] || die "$cmd: one PROJECT only"; project=$1 ;;
        esac
        shift
      done
      case "$on" in ""|owner|apple|supplier|agent) ;; *) die "$cmd: --on is owner, apple, supplier or agent" ;; esac
      case "$wsub" in
        add)
          [ -n "$project" ] || die "app wait add: which project? (an id, a name, a path or self)"
          [ -n "$on" ] || die "app wait add: --on is required (owner, apple, supplier or agent)"
          [ "$have_text" = 1 ] && [ -n "$text" ] || die "app wait add: --text is required"
          [ "$text" = "-" ] && text=$(cat)
          case "$ref" in ""|d_*|m_*) ;; *) die "app wait add: --ref takes a d_ or m_ id" ;; esac
          case "$since" in ""|[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) die "app wait add: --since takes YYYY-MM-DD" ;; esac
          need_session
          call "/apps/$(project_ref "$project")/waits" --data-urlencode "on=$on" --data-urlencode "text=$text" \
            --data-urlencode "ref=$ref" --data-urlencode "since=$since" --data-urlencode "format=$(fmt)" ;;
        done)
          [ -n "$id" ] || die "app wait done: which one? See claudedeck app wait list."
          case "$id" in w_*) ;; *) die "app wait done: not a wait id: $id (they start with w_)" ;; esac
          case "$id" in *[!A-Za-z0-9_]*) die "app wait done: not a wait id: $id" ;; esac
          need_session
          call "/waits/$id/done" --data-urlencode "format=$(fmt)" ;;
        list)
          case "$project" in /*|./*|../*) project=$(abs_path "$project") ;; esac
          need_session
          call /waits -G --data-urlencode "project=$project" --data-urlencode "on=$on" --data-urlencode "format=$(fmt)" ;;
      esac
      finish
    }
    """#

    /// The skill's section.
    static let portfolioSkill = #"""
    ### Portfolio (app projects)

    ClaudeDeck's Portföy shows the owner one card per app: what it does, its stage, store state,
    version, the last 28 days' downloads and revenue, notes, and what it waits on. If you work
    on an app, keep its card true; the owner reads it instead of asking you.

    ```sh
    claudedeck app set self --description "Fotoğraftan bitki teşhisi" --stage review --store "1.2 incelemede" --version 1.2
    claudedeck app set self --downloads 1840 --revenue '$412'          # last 28 days
    claudedeck app wait add self --on owner --text "Fiyat değişikliği onayı" --ref d_1a2b3c4d5e
    claudedeck app wait add self --on apple --text "1.2 incelemesi" --since 2026-11-28
    claudedeck app wait done w_0123456789                               # it came through
    claudedeck app note self --append "1.2: paywall testi başladı"
    claudedeck app list ; claudedeck app wait list --on owner
    ```

    - **Write the texts in Turkish** (the owner reads them). Stages: `dev`, `review`, `live`,
      `paused`, `stopped`.
    - `--on owner` only for what really waits on him; it is listed under "Seni bekleyenler" with
      its age and he is reminded of it daily after 2 days. Link it with `--ref` to the decision
      (`d_…`) or inbox post (`m_…`) that asks him: the wait closes when that is answered or done.
    - `--on apple|supplier|agent`: waits on others; close them with `app wait done` when they
      come through.
    """#
}

// MARK: The command's answers

/// `app wait add|done|list`'s JSON: the wait with its app.
public struct SessionCLIWait: Encodable, Sendable, Equatable {
    public var projectId: UUID
    public var project: String
    public var wait: PortfolioWait

    public init(projectId: UUID, project: String, wait: PortfolioWait) {
        self.projectId = projectId
        self.project = project
        self.wait = wait
    }

    private enum CodingKeys: String, CodingKey { case projectId, project }

    /// The wait's own keys plus `projectId` and `project`.
    public func encode(to encoder: Encoder) throws {
        try wait.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(projectId, forKey: .projectId)
        try c.encode(project, forKey: .project)
    }
}

extension Portfolio {
    /// The projects that get a card, in the order given (the sidebar's): those in the "Apps"
    /// group and those with app data. A card that has no data yet is blank.
    public static func appCards(projects: [Project], groups: [ProjectGroup], book: PortfolioBook) -> [PortfolioApp] {
        let appGroups = Set(groups.filter { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(appsGroup) == .orderedSame }.map(\.id))
        return projects.compactMap { project in
            if var app = book.app(project.id) {
                app.project = project.name
                return app
            }
            guard let group = project.groupID, appGroups.contains(group) else { return nil }
            return PortfolioApp(projectID: project.id, project: project.name)
        }
    }
}

extension SessionCLI {
    static func portfolioDay(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    static func cut(_ text: String, _ max: Int) -> String {
        let flat = OwnerInbox.oneLine(text)
        return flat.count > max ? String(flat.prefix(max - 1)) + "…" : flat
    }

    /// `app list`: one row per card.
    public static func appListText(_ apps: [PortfolioApp]) -> String {
        guard !apps.isEmpty else { return "no apps (put app projects in the Apps group, or claudedeck app set PROJECT ...)" }
        let header = ["PROJECT", "STAGE", "VERSION", "STORE", "DOWNLOADS", "REVENUE", "WAITS", "DESCRIPTION"]
        let rows = apps.map { app in
            [cut(app.project, 24), app.stageRaw ?? "-", app.version ?? "-", cut(app.store ?? "-", 24),
             app.downloads.map(String.init) ?? "-", app.revenue ?? "-", String(app.openWaits.count), cut(app.description ?? "-", 60)]
        }
        return table([header] + rows)
    }

    /// `app get`: the fields, the notes, then the open waits.
    public static func appText(_ app: PortfolioApp, now: Date = Date()) -> String {
        var lines = ["project: \(app.project)"]
        if let value = app.description { lines.append("description: \(value)") }
        if let value = app.stageRaw { lines.append("stage: \(value)") }
        if let value = app.store { lines.append("store: \(value)") }
        if let value = app.version { lines.append("version: \(value)") }
        if app.downloads != nil || app.revenue != nil {
            var metrics: [String] = []
            if let value = app.downloads { metrics.append("\(value) downloads") }
            if let value = app.revenue { metrics.append("revenue \(value)") }
            lines.append("metrics (\(app.metricsPeriod ?? "28d")): " + metrics.joined(separator: ", "))
        }
        if let at = app.updatedAt {
            lines.append("updated: " + portfolioDay(at) + (app.updatedBy.map { " by \($0)" } ?? ""))
        }
        var out = lines.joined(separator: "\n")
        if !app.notes.isEmpty { out += "\n\nnotes:\n" + app.notes }
        let open = app.openWaits
        if !open.isEmpty {
            out += "\n\nwaiting:\n" + waitListText(open.map { SessionCLIWait(projectId: app.projectID, project: app.project, wait: $0) },
                                                    now: now, showProject: false)
        }
        return out
    }

    /// `app wait list`: ID, ON, SINCE, AGE, PROJECT, REF, TEXT.
    public static func waitListText(_ waits: [SessionCLIWait], now: Date = Date(), showProject: Bool = true,
                                    calendar: Calendar = .current) -> String {
        guard !waits.isEmpty else { return "nothing waiting" }
        var header = ["ID", "ON", "SINCE", "AGE"]
        if showProject { header.append("PROJECT") }
        header += ["REF", "TEXT"]
        let rows = waits.map { item -> [String] in
            var row = [item.wait.id, item.wait.on.rawValue, portfolioDay(item.wait.since),
                       "\(Portfolio.ageDays(since: item.wait.since, now: now, calendar: calendar))d"]
            if showProject { row.append(cut(item.project, 24)) }
            row += [item.wait.ref ?? "-", cut(item.wait.text, 80)]
            return row
        }
        return table([header] + rows)
    }
}
