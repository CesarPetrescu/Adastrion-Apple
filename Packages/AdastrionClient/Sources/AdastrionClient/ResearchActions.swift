// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Research from the person's own Ledger: its connection and the runs it started here.
public enum ResearchAction {
    case connect(url: String, key: String), enable(Bool), options([String:Any]), test, disconnect
    case link(slug: String, project: String?)
    case stop, follow(title: String, objective: String, acceptance: String), publish([String])

    /// `run` is the research run acted on (stop, follow, publish).
    public func change(for run: Record = Record()) throws -> Change {
        switch self {
        case let .connect(url,key):
            guard let origin = Self.ledgerOrigin(url) else { throw CoreError("Use your Ledger's HTTPS address, such as https://ledger.example.com.") }
            let key = key.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !key.isEmpty else { throw CoreError("Enter the API key from Ledger → Agents.") }
            return Change("/api/research/connection","PUT",["url":origin,"apiKey":key])
        case .enable(let on): return Change("/api/research/connection","PATCH",["enabled":on])
        case .options(let values):
            let allowed: Set = ["harness","model","concurrency","windowStart","windowEnd","timeZone"]
            guard !values.isEmpty, Set(values.keys).isSubset(of:allowed) else { throw CoreError("Invalid research options.") }
            if let n = values["concurrency"] as? Int, !(1...6).contains(n) { throw CoreError("Choose 1 to 6 runs at once.") }
            if (values["windowStart"] as? String ?? "").isEmpty != (values["windowEnd"] as? String ?? "").isEmpty {
                throw CoreError("Set both hours, or leave both empty.")
            }
            return Change("/api/research/connection","PATCH",values)
        case .test: return Change("/api/research/connection/test")
        case .disconnect: return Change("/api/research/connection","DELETE")
        case let .link(slug,project):
            guard slug.range(of:"^[a-z0-9][a-z0-9-]{1,63}$",options:.regularExpression) != nil else { throw CoreError("Enter the Ledger project's slug.") }
            if let project, UUID(uuidString:project) == nil { throw CoreError("Choose a project.") }
            return Change("/api/research/link","PUT",["slug":slug,"projectId":project ?? NSNull()])
        case .stop, .follow, .publish: break
        }
        guard UUID(uuidString:run.id) != nil else { throw CoreError("Reload research.") }
        let root = "/api/research/" + run.id
        switch self {
        case .stop:
            guard run.text("state") != "ended" else { throw CoreError("This run has ended.") }
            return Change(root + "/stop")
        case let .follow(title,objective,acceptance):
            let criteria = acceptance.split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            let title = title.trimmingCharacters(in:.whitespacesAndNewlines), objective = objective.trimmingCharacters(in:.whitespacesAndNewlines)
            guard run.text("outcome") == "accepted" else { throw CoreError("Only accepted research can be continued.") }
            guard !title.isEmpty, title.count <= 200, !objective.isEmpty, objective.count <= 8000, !criteria.isEmpty else {
                throw CoreError("Enter a title, what to add and at least one acceptance criterion.")
            }
            return Change(root + "/continue","POST",["title":title,"objective":objective,"acceptance":criteria])
        case .publish(let paths):
            guard run.text("outcome") == "accepted", run.strings("publishedPaths").isEmpty else { throw CoreError("This run can no longer publish.") }
            guard (1...10).contains(paths.count), Set(paths).count == paths.count else { throw CoreError("Choose up to 10 files.") }
            return Change(root + "/publish","POST",["paths":paths])
        default: throw CoreError("Invalid research action.")
        }
    }

    /// A Ledger address as typed: its HTTPS origin (a bare host gets https://), or nil when it cannot be one.
    public static func ledgerOrigin(_ input: String) -> String? {
        let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.range(of:"^[a-zA-Z][a-zA-Z0-9+.-]*://",options:.regularExpression) == nil ? "https://" + text : text
        guard let parts = URLComponents(string:full), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, ["","/"].contains(parts.path) else { return nil }
        return "https://" + host.lowercased() + (parts.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")
    }

    /// Running, Finishing, or how an ended run ended.
    public static func state(_ run: Record) -> String {
        switch run.text("state") {
        case "ended":
            return ["review":"Awaiting review","question":"Owner question","accepted":"Accepted","failed":"Stopped","ended":"Ended"][run.text("outcome")]
                ?? run.text("outcome","Ended")
        case "ending": return "Finishing"
        default: return "Running"
        }
    }
}
