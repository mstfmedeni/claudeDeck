import Foundation

/// Decommission deletes (agent API 1.7, `/me` feature `decom_delete`, admin token):
/// `server project rm PROJECT`, `server domain rm DOMAIN`, `server pg drop SERVER DB`,
/// `server image rm SERVER IMAGE`. Each is the owner's dialog (gate `.owner`): the panel's 428
/// summary (Turkish) and its `confirm` (the target's exact name) go to the Onaylar queue, and only
/// a yes sends the delete again with that `confirm`. One approval per call; nothing is batched.
/// A 409 (domains still linked to the project, a container still using the image) comes back as is.
extension ServerPlanCLI.Runner {
    func performDecom(_ command: ServerPlanCLI.Command, form: [String: String]) async throws -> ServerPlanCLI.Outcome {
        switch command.name {
        case "project-rm":
            let project = try await projectID(form["project"])
            let data = try await gated(command, "DELETE", "/projects/\(project)", target: form["project"] ?? String(project), timeout: 150)
            log("project rm #\(project)")
            return ServerPlanCLI.Outcome(json: data, text: Self.message(data, "deleted project #\(project)"))
        case "domain-rm":
            let domain = try await domainID(form["domain"])
            let data = try await gated(command, "DELETE", "/domains/\(domain.id)", target: domain.fqdn, timeout: 150)
            log("domain rm \(domain.fqdn) (#\(domain.id))")
            return ServerPlanCLI.Outcome(json: data, text: Self.message(data, "deleted domain \(domain.fqdn)"))
        case "pg-drop":
            let server = try await serverID(form["server"])
            let name = try Self.decomName(form["database"], what: "database name", pattern: /[A-Za-z0-9_][A-Za-z0-9_-]{0,62}/)
            let data = try await gated(command, "DELETE", "/servers/\(server)/pg/databases/\(ServerPlanClient.pathComponent(name))",
                                       target: name, timeout: 150)
            log("pg drop \(name) on server #\(server)")
            return ServerPlanCLI.Outcome(json: data, text: Self.message(data, "dropped database \(name)"))
        case "image-rm":
            let server = try await serverID(form["server"])
            let image = try Self.decomName(form["image"], what: "image (NAME:TAG)", pattern: /[A-Za-z0-9][A-Za-z0-9._\/:@-]{0,254}/)
            let data = try await gated(command, "DELETE", "/servers/\(server)/images", query: [URLQueryItem(name: "image", value: image)],
                                       target: image, timeout: 150)
            log("image rm \(image) on server #\(server)")
            return ServerPlanCLI.Outcome(json: data, text: Self.message(data, "removed image \(image)"))
        default:
            throw Refusal(outcome: .error(400, "unknown_command", command.name, exit: .usage))
        }
    }

    static func decomName(_ value: String?, what: String, pattern: Regex<Substring>) throws -> String {
        let name = (value ?? "").trimmingCharacters(in: .whitespaces)
        guard name.wholeMatch(of: pattern) != nil else {
            throw Refusal(outcome: .error(400, "bad_name", "not a valid \(what): \(name)", exit: .usage))
        }
        return name
    }
}
