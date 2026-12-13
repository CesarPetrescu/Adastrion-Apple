// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What a consent decision approves: the newest `consent` event's first ref, shown whole with its digest.
public struct ConsentPackage {
    public let digest: String
    public let objective: String
    public let acceptance: [String]
    /// Each source: `title`/`locator`, `type`, `status`, `excerpt`; no `projectId` means personal material.
    public let sources: [Record]
    /// Projects whose context may go to a computer: `projectId`, `name`, `policy` (ask, allow, deny), `revision`.
    public let projects: [Record]
    /// Why it asks (`personal`, `other_project`).
    public let reasons: [String]
    public var pending: [Record] { projects.filter { $0.text("policy", "ask") == "ask" } }

    public init?(events: [Record]) {
        guard let event = events.last(where: { $0.text("kind") == "consent" }),
              let first = (event.fields["refs"] as? [[String: Any]])?.first else { return nil }
        let ref = Record(first), package = ref.object("package")
        digest = ref.text("digest")
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { return nil }
        objective = package.text("objective")
        acceptance = package.strings("acceptance")
        sources = package.records("sources")
        projects = package.records("projectPermissions").filter { UUID(uuidString: $0.text("projectId")) != nil }
        reasons = ref.strings("reasons")
    }
}

public enum Decision: Equatable {
    /// Allow once (a computer task) or send once (a project share).
    case allow
    case decline
    /// A computer task: allow once and remember the pending projects for this folder.
    case allowProjects
    /// A project share of personal material: always allow it for this project, after its confirmation.
    case alwaysProject(revision: Int)

    public func offered(for task: Record, package: ConsentPackage) -> Bool {
        let device = task.text("destination") == "device_code"
        switch self {
        case .allow, .decline: return true
        case .allowProjects: return device && !package.pending.isEmpty
        case .alwaysProject: return !device && package.reasons == ["personal"] && !task.text("projectId").isEmpty
        }
    }

    public func change(for task: Record, package: ConsentPackage, key: String) throws -> Change {
        guard UUID(uuidString: task.id) != nil, task.text("state") == "waiting", task.text("reason") == "consent" else {
            throw CoreError("This task no longer waits for your decision.")
        }
        guard offered(for: task, package: package) else { throw CoreError("This card cannot remember that.") }
        var body: [String: Any] = ["decision": self == .decline ? "decline" : "approve", "digest": package.digest, "requestKey": key]
        if self == .allowProjects {
            body["rememberProjects"] = package.pending.map { ["projectId": $0.text("projectId"), "expectedRevision": $0.number("revision") ?? 0] }
        }
        if case .alwaysProject(let revision) = self { body["rememberPersonal"] = ["expectedRevision": max(0, revision), "confirmed": true] }
        return Change("/api/agent-tasks/" + task.id + "/consent", "POST", body)
    }
}

/// Needs you rows that are dismissed or retried in place.
public enum InboxAction {
    case dismiss, retry, clearBlocker

    public func change(for item: Record) throws -> Change {
        switch self {
        case .clearBlocker:
            guard item.text("kind") == "task", item.text("state") == "needs_input", !item.text("blockerSeq").isEmpty else {
                throw CoreError("This problem can’t be dismissed.")
            }
            return Change("/api/attention/blockers", "POST", ["seqs": [item.text("blockerSeq")], "dismissed": true])
        case .dismiss, .retry:
            guard item.text("kind") == "command", UUID(uuidString: item.text("chatId")) != nil,
                  UUID(uuidString: item.text("commandId")) != nil else { throw CoreError("This message is no longer available.") }
            return Change("/api/chats/\(item.text("chatId"))/commands/\(item.text("commandId"))", "POST",
                          ["action": self == .retry ? "retry" : "dismiss"])
        }
    }
}
