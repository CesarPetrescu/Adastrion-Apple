// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct Assignment: Equatable {
    public var objective = ""
    public var acceptance = ""
    public var destination = "private"
    public var folder = ""
    public var worktree = true
    public var requestID = UUID().uuidString
    public init() {}

    public func change(for agent: Record, folders: [Record], computers: [Record]) throws -> Change {
        let prompt = objective.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !prompt.isEmpty, UUID(uuidString:agent.id) != nil, agent.text("state") == "active",
              ["private", "specialist", "device_code"].contains(destination) else {
            throw CoreError("Select an active teammate and enter a task.")
        }
        guard (agent.text("kind") == "specialist") == (destination == "specialist") else { throw CoreError("Select the correct teammate for this destination.") }
        let criteria = acceptance.split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        var body: [String:Any] = ["destination":destination,"objective":prompt,"requestKey":requestID,"acceptance":criteria]
        if destination == "specialist", !agent.text("projectId").isEmpty { body["projectId"] = agent.text("projectId") }
        if destination == "device_code" {
            guard agent.text("kind") == "atlas", agent.text("projectId").isEmpty,
                  let target = folders.first(where: { $0.id == folder }), target.flag("atlasDelegation"),
                  let computer = computers.first(where: { $0.id == target.text("deviceId") }), computer.flag("online")
            else { throw CoreError("Use your personal Atlas with a connected computer and a locally approved folder.") }
            body["target"] = ["deviceId":computer.id,"workspaceId":target.id,"mode":worktree ? "worktree":"direct"]
        }
        return Change("/api/agents/" + agent.id + "/tasks","POST",body)
    }
}

public enum WorkAction {
    case stop, resume, redirect(String), message(String)
    public func change(for task: Record, key: String) throws -> Change {
        guard UUID(uuidString:task.id) != nil, let revision = task.number("revision"), revision > 0 else {
            throw CoreError("Reload the task before continuing.")
        }
        let path = "/api/agent-tasks/" + task.id
        var data: [String:Any] = ["requestKey":key,"expectedRevision":revision]
        switch self {
        case .message(let text):
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CoreError("Write a message.") }
            return Change(path+"/messages","POST",["text":text,"kind":"info","requestKey":key])
        case .stop: data["action"] = "stop"
        case .resume: data["action"] = "resume"
        case .redirect(let text):
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CoreError("Enter a new objective.") }
            data["action"] = "redirect"
            data["objective"] = text
        }
        return Change(path+"/control","POST",data)
    }
}
