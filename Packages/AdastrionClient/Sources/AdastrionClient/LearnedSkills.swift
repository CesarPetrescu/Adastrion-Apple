// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Learned skills: a completed task's draft, then review, edit, activate, turn on or off, or discard.
/// A skill record is the list row merged with GET /api/agent-skills/:id (its permissions and its body).
public enum SkillAction {
    case draft, save(String), activate, enable(Bool), discard

    public func change(for item: Record) throws -> Change {
        guard UUID(uuidString: item.id) != nil else { throw CoreError("Skill unavailable.") }
        if case .draft = self {
            guard item.text("state") == "completed" else { throw CoreError("Only a completed task can be saved as a skill.") }
            return Change("/api/agent-tasks/" + item.id + "/skill-draft")
        }
        let root = "/api/agent-skills/" + item.id
        let revision = item.text("revision")
        let draft = item.text("status") == "draft" && revision.count == 64
        switch self {
        case .save(let body):
            guard draft, item.flag("canEdit"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CoreError("Only a draft you can edit is saved.")
            }
            return Change(root, "PATCH", ["expectedRevision": revision, "body": body])
        case .activate:
            guard draft, item.flag("canActivate") else { throw CoreError("The project owner must activate this draft.") }
            return Change(root + "/activate", "POST", ["expectedRevision": revision])
        case .enable(let on):
            guard item.text("status") == "active", item.flag("canActivate") else { throw CoreError("The project owner manages this skill.") }
            let project = item.text("projectId")
            if project.isEmpty { return Change(root + "/enabled", "POST", ["enabled": on]) }
            guard UUID(uuidString: project) != nil else { throw CoreError("Project unavailable.") }
            return Change("/api/projects/" + project + "/skills/" + item.id, "PATCH", ["enabled": on])
        case .discard:
            guard item.flag("canDiscard") else { throw CoreError("This draft can’t be discarded here.") }
            return Change(root, "DELETE")
        case .draft: throw CoreError("Invalid change.")
        }
    }
}
