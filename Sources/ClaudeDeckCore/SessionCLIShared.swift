import Foundation

/// Shared (standing agent) projects (`Project.shared`): projects whose Claude sessions are
/// meant to receive requests from any other project's sessions, e.g. a review gate that stops
/// itself (`close self --keep`) between requests. For a Claude session of such a project:
/// - `send` while it runs is typed (`delivery`'s `targetShared`), never a note;
/// - `send --enter` while a session stopped it resumes it with the text as its first message
///   (`sendMayResume`'s `targetShared`; `autoResume` still leaves owner-stopped ones alone);
/// - its own `send --enter` (a verdict, a reply) resumes any listed session a session stopped,
///   while sessions may type into Claude (`sendMayResume`'s `callerShared`);
/// - `resume` works for any caller, unless the owner stopped it (`mayResume`, `403 owner_stopped`).
/// Close, remove, restart and compact keep their rules: strangers still can't end it.
///
/// `claudedeck project set PROJECT --shared|--no-shared`: a session sets its own project, a
/// coordinator project's sessions any project (`403 not_coordinator` otherwise). The owner
/// sets it from the project's context menu. Contract: docs/agents.md.
extension SessionCLI {
    /// `POST /v1/cli/projects/{ref}/shared` (`shared=1|0`); nil for every other path.
    static func projectSharedMatch(method: String, rest: [String]) -> Match? {
        guard rest.count == 3, rest[0] == "projects", rest[2] == "shared" else { return nil }
        return method == "POST" ? .route(.setProjectShared(AgentHTTP.percentDecode(rest[1]))) : .methodNotAllowed
    }

    /// Whether a session of `callerProject` may turn `target`'s shared switch on or off: its own
    /// project, or any project from a coordinator project.
    public static func maySetShared(callerProject: Project?, target: UUID) -> Bool {
        guard let callerProject else { return false }
        return callerProject.isCoordinator || callerProject.id == target
    }

    /// `project set` on another project without the coordinator switch (`403 not_coordinator`).
    public static let notCoordinatorForShared = failure(
        403, "not_coordinator",
        message: "a session sets its own project (a coordinator project's sessions set any project)",
        exit: .refused)

    /// The form's `shared`: `1` on, `0` off, anything else nil (`400 bad_request`).
    public static func sharedValue(_ form: [String: String]) -> Bool? {
        switch form["shared"] {
        case "1": true
        case "0": false
        default: nil
        }
    }

    // MARK: The script's part

    /// Lines of `claudedeck help`.
    static let projectSharedUsage = #"""
      claudedeck project set PROJECT --shared|--no-shared [--json]
          Marks PROJECT as a shared (standing agent) project, or not: any session may then send
          to its Claude sessions (typed, not a note) and resume the ones a session stopped
          (send --enter, or resume); the ones the owner stopped stay stopped. This session's own
          project (self), or any project from a coordinator project.
    """#

    /// The shell function behind `claudedeck project set …`.
    static let projectSharedScript = #"""
    cmd_project_set() {
      project=""; shared=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --shared) [ "$shared" != 0 ] || die "project set: --shared or --no-shared, not both"; shared=1 ;;
          --no-shared) [ "$shared" != 1 ] || die "project set: --shared or --no-shared, not both"; shared=0 ;;
          --json) json=1 ;;
          -*) die "project set: unknown option $1" ;;
          *) [ -z "$project" ] || die "project set: one PROJECT only"; project=$1 ;;
        esac
        shift
      done
      [ -n "$project" ] || die "project set: which project? (an id, a name, a path or self)"
      [ -n "$shared" ] || die "project set: --shared or --no-shared"
      need_session
      call "/projects/$(project_ref "$project")/shared" --data-urlencode "shared=$shared" --data-urlencode "format=$(fmt)"
      finish
    }
    """#

    /// The skill's section.
    static let projectSharedSkill = #"""
    ### Shared (standing agent) projects

    Some projects run standing agents other projects' sessions send requests to (a design or
    release review gate, an idea scout). Such a project is marked shared (the owner's project
    menu "Shared Agent", or `claudedeck project set`):

    ```sh
    claudedeck project set self --shared [--json]       # this project receives requests
    claudedeck project set DesignGate --no-shared       # from a coordinator project: any project
    claudedeck send GATE_SESSION_ID --enter -- "Review the onboarding screens in ~/app (branch x)"
    claudedeck resume GATE_SESSION_ID --prompt "…"      # explicit, any session
    ```

    - To a Claude session of a shared project, `send` is typed (submitted) even when the user
      doesn't let sessions type into Claude, and when it is stopped because a session closed it
      (e.g. `close self --keep`), `send` resumes it with your text as its first message
      (`resumed`, or `resume_queued`), whoever started it. Needs "Sessions may add projects and
      start Claude sessions". `resume ID` works too, for any session.
    - One that ended by itself (a crash, `/exit`) is resumed by `send` too.
    - One the user stopped stays stopped: `send` gives exit 1 `not_running`, `resume` exit 4
      `owner_stopped` (only the owner resumes it). Tell the user instead of retrying.
    - A shared project's session answers with `send ID --enter`: a requester that closed itself
      (`close self --keep`) resumes with the answer, if sessions may type into Claude. One
      removed from the list (`--remove`) doesn't.
    - Closing, removing, restarting and compacting a shared session follow the usual rules
      (`not_yours` for sessions you didn't start).
    - A standing agent: `claudedeck close self --keep` when the request is answered; the next
      request resumes you.
    - `project set`: your own project (`self`), or any project when your project is a
      coordinator project; exit 4 `not_coordinator` otherwise. `claudedeck projects` shows
      `(shared)` after the name (`--json`: `"shared":true`).
    """#
}

/// `POST /v1/cli/projects/{ref}/shared`: `{"project":…,"shared":true}`.
public struct SessionCLIProjectShared: Encodable, Sendable, Equatable {
    public var project: String
    public var shared: Bool

    public init(project: String, shared: Bool) {
        self.project = project
        self.shared = shared
    }

    public var text: String {
        shared ? "\(project): shared (any session may message and resume it)" : "\(project): not shared"
    }
}
