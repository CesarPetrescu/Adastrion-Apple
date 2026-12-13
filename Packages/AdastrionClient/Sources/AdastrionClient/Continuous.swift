// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Continuous work runs of a project (administrators during rollout). Controls carry the run's revision.
public enum ContinuousAction {
    case create(task: String, title: String, model: String, minutes: Int, start: Bool)
    case control(String)
    case delete

    public static let durations = [(60,"1 hour"),(180,"3 hours"),(480,"8 hours"),(1440,"1 day"),(4320,"3 days")]

    /// Controls the run offers in its state; `retry` resumes a stalled run.
    public static func controls(_ run: Record) -> [String] {
        guard run.flag("canControl") else { return [] }
        let state = run.text("state")
        if state == "waiting" && run.text("waitingReason") == "stalled" { return ["retry","stop"] }
        switch state {
        case "draft": return ["start","delete"]
        case "running", "waiting": return ["pause","stop"]
        case "paused": return ["resume","stop"]
        case "finished": return ["delete"]
        default: return []
        }
    }

    public func change(project: String, run: Record = Record()) throws -> Change {
        guard UUID(uuidString:project) != nil else { throw CoreError("Project unavailable.") }
        if case .create(let task, let title, let model, let minutes, let start) = self {
            let work = task.trimmingCharacters(in:.whitespacesAndNewlines), name = title.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !work.isEmpty else { throw CoreError("Describe the task.") }
            guard work.count <= 16_000, name.count <= 120 else { throw CoreError("Use up to 16,000 characters for the task and 120 for the title.") }
            guard !model.isEmpty else { throw CoreError("Choose a model.") }
            guard (10...44_640).contains(minutes) else { throw CoreError("Choose how long the run may work.") }
            var body: [String:Any] = ["task":work,"model":model,"thinking":"off","durationMinutes":minutes,"start":start]
            if !name.isEmpty { body["title"] = name }
            return Change("/api/projects/\(project)/continuous","POST",body)
        }
        guard UUID(uuidString:run.id) != nil, run.text("projectId") == project, let revision = run.number("revision") else {
            throw CoreError("Refresh this run and try again.")
        }
        let root = "/api/continuous/" + run.id
        switch self {
        case .control(let name):
            guard Self.controls(run).contains(name), name != "delete" else { throw CoreError("This run no longer offers that.") }
            return Change(root + "/" + (name == "retry" ? "resume" : name),"POST",["expectedRevision":revision])
        case .delete:
            guard Self.controls(run).contains("delete") else { throw CoreError("Stop the run before deleting it.") }
            return Change(root,"DELETE")
        case .create: throw CoreError("Invalid run change.")
        }
    }
}
