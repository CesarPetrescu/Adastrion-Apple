// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A coworker's profile form: Add coworker (POST /api/agents) and its settings (PATCH /api/agents/:id).
public struct CoworkerForm: Equatable {
    public var name = ""
    public var description = ""
    public var instructions = ""
    public var harness = "pi"
    public var model = ""
    public var thinking = "high"
    /// Empty: personal. Otherwise a project the person owns.
    public var projectId = ""
    public var requestID = UUID().uuidString
    public init() {}
    public init(_ agent: Record) {
        name = agent.text("name")
        description = agent.text("description")
        instructions = agent.text("instructions")
        harness = agent.text("harness", "pi")
        model = agent.text("model")
        thinking = agent.text("thinking", "high")
        projectId = agent.text("projectId")
    }
    /// The editable fields; the request key is not one.
    public static func == (a: Self, b: Self) -> Bool {
        [a.name, a.description, a.instructions, a.harness, a.model, a.thinking, a.projectId] ==
            [b.name, b.description, b.instructions, b.harness, b.model, b.thinking, b.projectId]
    }

    public func create() throws -> Change {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !model.isEmpty else { throw CoreError("Enter a name and choose a model.") }
        var body: [String: Any] = ["requestKey": requestID, "scope": projectId.isEmpty ? "personal" : "project", "name": title,
                                   "description": description, "instructions": instructions, "harness": harness,
                                   "model": model, "thinking": thinking]
        if !projectId.isEmpty {
            guard UUID(uuidString: projectId) != nil else { throw CoreError("Choose a project you own.") }
            body["projectId"] = projectId
        }
        return Change("/api/agents", "POST", body)
    }

    /// Only what changed since `agent` was loaded, fenced on its revision.
    public func save(_ agent: Record) throws -> Change {
        guard UUID(uuidString: agent.id) != nil, agent.flag("canManage"), let revision = agent.number("revision"), revision > 0 else {
            throw CoreError("Only its manager changes this coworker.")
        }
        let base = CoworkerForm(agent)
        var body: [String: Any] = ["expectedRevision": revision]
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.text("kind") != "atlas" && title != base.name {
            guard !title.isEmpty else { throw CoreError("Enter a name.") }
            body["name"] = title
        }
        for (key, value, old) in [("description", description, base.description), ("instructions", instructions, base.instructions),
                                  ("harness", harness, base.harness), ("model", model, base.model), ("thinking", thinking, base.thinking)]
        where value != old { body[key] = value }
        guard body.count > 1 else { throw CoreError("Nothing changed.") }
        return Change("/api/agents/" + agent.id, "PATCH", body)
    }
}

public enum CoworkerAction {
    case archive(Bool), mute(Bool), delete(keepHomes: Bool, revision: Int)

    public func change(for agent: Record) throws -> Change {
        guard UUID(uuidString: agent.id) != nil else { throw CoreError("Coworker unavailable.") }
        let root = "/api/agents/" + agent.id
        if case .mute(let on) = self { return Change(root + "/prefs", "PUT", ["muted": on]) }
        guard agent.flag("canManage") else { throw CoreError("Only its manager changes this coworker.") }
        switch self {
        case .archive(let on):
            guard let revision = agent.number("revision"), revision > 0 else { throw CoreError("Reload this coworker first.") }
            return Change(root + (on ? "/archive" : "/unarchive"), "POST", ["expectedRevision": revision])
        case .delete(let keep, let revision):
            guard agent.text("kind") == "specialist", revision > 0 else { throw CoreError("Only a specialist can be deleted.") }
            return Change(root, "DELETE", query: ["expectedRevision": String(revision), "homes": keep ? "keep" : "delete"])
        case .mute: throw CoreError("Invalid change.")
        }
    }
}

public extension AccessChoice {
    /// A coworker's Access row: only the policies Core saves for that permission (`decide` has no Don't allow, as on the web),
    /// then the way back to the next setting when the server names one (`inherit.label`).
    static func coworker(_ line: Record) -> [(label: String, choice: AccessChoice)] {
        let words: [String] = switch line.text("permission") {
        case "decide": ["Wait for me", "Decide for 1 hour", "Decide today", "Always decide and tell me"]
        case "save_files": ["Ask before saving", "Save without review for 1 hour", "Save without review today", "Always save without review", "Don't save files"]
        default: ["Ask every time", "Allow for 1 hour", "Allow today", "Allow always", "Don't allow"]
        }
        let choices = [AccessChoice("ask"), AccessChoice("allow", until: "hour"), AccessChoice("allow", until: "today"),
                       AccessChoice("allow", until: "forever"), AccessChoice("deny")]
        let back = line.object("inherit").text("label")
        return zip(words, choices).map { ($0, $1) } + (back.isEmpty ? [] : [(back, AccessChoice("inherit"))])
    }
}
