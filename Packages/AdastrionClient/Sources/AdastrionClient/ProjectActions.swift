// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct Change {
    public let path: String
    public let method: String
    public let body: [String:Any]?
    public let query: [String:String]
    init(_ path: String, _ method: String = "POST", _ body: [String:Any]? = nil, query: [String:String] = [:]) {
        self.path = path
        self.method = method
        self.body = body
        self.query = query
    }
    public func send(using api: CoreAPI) async throws -> Record {
        try await api.call(path, method, body, query: query)
    }
}

public enum ProjectAction {
    case invitation(accept: Bool)
    case edit(name: String, instructions: String)
    case invite(String)
    case remove(Record)
    case transfer(Record)
    case skill(String, enabled: Bool)

    public func change(for group: Record, actor: String) throws -> Change {
        if case .invitation(let accept) = self {
            let id = group.text("projectId")
            guard UUID(uuidString: id) != nil else { throw CoreError("Invitation is no longer available.") }
            let root = "/api/project-invitations/" + id
            return accept ? Change(root + "/accept") : Change(root, "DELETE")
        }
        guard !actor.isEmpty, UUID(uuidString: group.id) != nil else { throw CoreError("Project unavailable.") }
        let root = "/api/projects/" + group.id
        let owner = group.text("role") == "owner" && group.text("ownerId") == actor
        if case .remove(let member) = self {
            guard UUID(uuidString: member.id) != nil, member.text("role") == "member",
                  member.id == actor || owner else { throw CoreError("Only owners can remove other members.") }
            return Change(root + "/members/" + member.id, "DELETE")
        }
        guard owner else { throw CoreError("Only the project owner can make this change.") }
        switch self {
        case .edit(let name, let instructions):
            let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !title.isEmpty else { throw CoreError("Enter a project name.") }
            return Change(root, "PATCH", ["name": title, "instructions": instructions])
        case .invite(let email):
            let address = email.trimmingCharacters(in:.whitespacesAndNewlines)
            guard address.contains("@") else { throw CoreError("Enter an account email.") }
            return Change(root + "/members", "POST", ["email":address])
        case .transfer(let member):
            guard UUID(uuidString: member.id) != nil, member.text("role") == "member",
                  member.text("status") == "active" else { throw CoreError("Choose an active project member.") }
            return Change(root + "/owner","POST",["userId":member.id])
        case .skill(let id, let enabled):
            guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { throw CoreError("Invalid skill.") }
            return Change(root + "/skills/" + id,"PATCH",["enabled":enabled])
        default: throw CoreError("Invalid project change.")
        }
    }
}
