// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Project settings → Agents & work (PATCH /api/projects/:id, the project owner only): how the coordinator's workers share
/// the files, how many run at once, and whether the project's chats share one Chrome profile. One field per change, as the
/// web saves them; Core has no revision on this route, so the screen reads the project again after each one.
public enum ProjectAgents {
    case workspaces(String), workers(Int), chromeLogins(Bool)

    public func change(for project: Record, actor: String) throws -> Change {
        guard UUID(uuidString: project.id) != nil else { throw CoreError("Project unavailable.") }
        guard Self.isOwner(project, actor: actor) else { throw CoreError("Only the project owner can do that.") }
        let body: [String: Any]
        switch self {
        case .workspaces(let mode):
            guard ["parallel", "shared"].contains(mode) else { throw CoreError("Choose Parallel or Shared.") }
            body = ["agentWorkspaceMode": mode]
        case .workers(let count):
            guard Self.workerChoices.contains(count) else { throw CoreError("Choose 1 to 6 workers.") }
            guard Self.mode(of: project) == "parallel" else { throw CoreError("A shared workspace runs one worker at a time.") }
            body = ["agentConcurrency": count]
        case .chromeLogins(let on): body = ["chromePersistence": on]
        }
        return Change("/api/projects/" + project.id, "PATCH", body)
    }

    public static let workerChoices = 1...6

    public static func isOwner(_ project: Record, actor: String) -> Bool {
        !actor.isEmpty && project.text("role") == "owner" && project.text("ownerId") == actor
    }
    public static func mode(of project: Record) -> String { project.text("agentWorkspaceMode") == "shared" ? "shared" : "parallel" }
    /// Workers at once as the project runs them: one in a shared workspace, else its setting (3 by default).
    public static func workerCount(of project: Record) -> Int { mode(of: project) == "shared" ? 1 : project.number("agentConcurrency") ?? 3 }

    /// The row that opens Agents & work: "Shared workspace" or "Parallel · up to 3 at once".
    public static func summary(_ project: Record) -> String {
        mode(of: project) == "shared" ? "Shared workspace" : "Parallel · up to \(workerCount(of: project)) at once"
    }

    public static func modeHelp(_ mode: String) -> String {
        mode == "shared" ? "Workers share one workspace and take turns." : "Each worker gets its own copy of the files; results are combined with conflict checks."
    }

    /// Changing the project's Chrome storage stops its workspaces; turning it off also deletes the shared profile.
    public static func chromeWarning(on: Bool) -> (title: String, message: String, confirm: String) {
        ("Change project Chrome storage?",
         "Project workspaces, terminals and dev servers will stop. Stop running agents first. " + (on ? "All members can use logins saved in the shared Chrome profile. Chats can opt out."
            : "The shared Chrome profile and its saved cookies and logins will be deleted."),
         on ? "Share logins" : "Delete shared logins")
    }

    /// The project a save or a read answered, checked to be this one.
    public static func project(_ answer: Record, id: String) throws -> Record {
        let project = answer.object("project")
        guard !id.isEmpty, project.id.lowercased() == id.lowercased() else { throw CoreError("Project could not be verified.") }
        return project
    }

    /// Project files allowed on computers: the three choices of a folder, in Android's words.
    public static let policies: [(value: String, label: String)] = [("allow", "Allow automatically"), ("ask", "Ask for each task"), ("deny", "Block")]

    /// This project's row among one folder's choices (GET or PUT /api/code/workspaces/:id/projects), nil when the folder has
    /// no choice for it.
    public static func permission(in answer: Record, project: String) -> Record? {
        answer.records("projects").first { !project.isEmpty && $0.text("projectId").lowercased() == project.lowercased() }
    }

    /// The line under a folder's row: its path, and when its switches on the computer keep work from running there.
    public static func folderNote(_ folder: Record) -> String {
        folder.flag("appControl") && folder.flag("atlasDelegation") ? folder.text("displayPath")
            : [folder.text("displayPath"), "App control or Atlas is off on the computer"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
