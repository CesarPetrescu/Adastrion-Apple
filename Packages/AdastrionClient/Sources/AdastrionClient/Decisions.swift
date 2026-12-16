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
    /// A held follow-up message's seq: this card decides that one message, never the task.
    public let message: String?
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
        message = ref.text("message").isEmpty ? ref.number("message").map(String.init) : ref.text("message")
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
        case .allowProjects: return device && package.message == nil && !package.pending.isEmpty
        case .alwaysProject: return !device && package.message == nil && package.reasons == ["personal"] && !task.text("projectId").isEmpty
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

public extension Record {
    /// Review holds stay visible in Failures regardless of age or which decision filters are selected.
    var isMessageFailure: Bool { text("kind") == "command" && ["recovery","failed"].contains(text("state")) }

    /// Core independently rechecks chat ownership, workspace and access before starting an isolated process.
    var mayPrepareAgent: Bool {
        UUID(uuidString:id) != nil && text("mode") == "agent" && !managed && !isCode && !archived
            && text("parentChatId").isEmpty && !flag("temporary") && !["shared","agent","project"].contains(text("chromeStorage"))
    }
}

/// Each message still requires its own review before retrying.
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
            // only a row Core lists now (in review or failed); a replaced original is cancelled and never sent again
            guard item.text("kind") == "command", ["recovery", "failed"].contains(item.text("state")), UUID(uuidString: item.text("chatId")) != nil,
                  UUID(uuidString: item.text("commandId")) != nil else { throw CoreError("This message is no longer available.") }
            if self == .dismiss && item.text("key").hasPrefix("wake_failed:") { throw CoreError("An update that did not arrive is sent again, not dismissed.") }
            return Change("/api/chats/\(item.text("chatId"))/commands/\(item.text("commandId"))", "POST",
                          ["action": self == .retry ? "retry" : "dismiss"])
        }
    }
}

public enum TaskRead {
    /// How far a task page marks seen: no further than both the task it shows and the events it loaded (a result that
    /// landed after the task was read stays unread), and only past what is already seen.
    public static func seen(task: Record, events: [Record]) -> Int? {
        guard let tail = events.last?.number("seq"), let last = task.number("lastSeq") else { return nil }
        let seq = min(tail, last)
        return seq > (task.number("seenSeq") ?? 0) ? seq : nil
    }
}

public extension CoreAPI {
    /// A task's events through its newest: Core sends at most 200 after a cursor, so this reads on until a page reaches `lastSeq`.
    func taskEvents(_ id: String) async throws -> [Record] {
        guard UUID(uuidString: id) != nil else { throw CoreError("This task is not available.") }
        var events: [Record] = [], cursor = 0
        while true {
            let page = try await call("/api/agent-tasks/\(id)/events", query: ["after": String(cursor)])
            let more = page.records("events")
            guard let next = more.last?.number("seq"), next > cursor else { return events }
            events += more
            cursor = next
            if cursor >= page.number("lastSeq") ?? 0 { return events }
        }
    }

    /// A task's or work item's run, read only: its newest 80 entries, or the 80 before `before` (for `Transcript.page`).
    func history(_ chat: String, before: String? = nil) async throws -> Record {
        guard UUID(uuidString: chat) != nil else { throw CoreError("This conversation is not available.") }
        return try await call("/api/chats/" + chat, query: before.map { ["limit": "80", "before": $0] } ?? ["limit": "80"])
    }
}
