// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Personal or project memories. Edits and forgets are fenced by the memory's revision.
public enum MemoryAction {
    case create(String), edit(String), forget, restore
    /// A decision on a memory waiting for a look (`review` item: `reason`, `memory`, `other`).
    case review(String)

    public func change(for memory: Record = Record(), project: String? = nil, other: Record? = nil) throws -> Change {
        let root = project.map { "/api/projects/" + $0 + "/memories" } ?? "/api/memories"
        if let project, UUID(uuidString:project) == nil { throw CoreError("Select an available project.") }
        func text(_ value: String) throws -> String {
            let content = value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !content.isEmpty, content.count <= 4000 else { throw CoreError("Write the memory (up to 4,000 characters).") }
            return content
        }
        if case .create(let value) = self { return Change(root,"POST",["content":try text(value)]) }
        guard UUID(uuidString:memory.id) != nil else { throw CoreError("Reload the memories.") }
        let item = root + "/" + memory.id, revision = memory.number("revision") ?? 1
        switch self {
        case .edit(let value): return Change(item,"PATCH",["content":try text(value),"revision":revision])
        case .forget: return Change(item,"DELETE",query:["revision":String(revision)])
        case .restore: return Change(item + "/restore")
        case .review(let action):
            guard Self.choices.values.contains(where: { $0.contains { $0.action == action } }) else { throw CoreError("Choose an option.") }
            var body: [String:Any] = ["action":action,"revision":revision]
            if ["replace","keep_newer","keep_older","merge"].contains(action), let other { body["otherRevision"] = other.number("revision") ?? 1 }
            return Change(item + "/review","POST",body)
        case .create: throw CoreError("Invalid memory action.")
        }
    }

    public static let choices: [String:[(action: String, label: String)]] = [
        "update": [("replace","Replace"),("keep_both","Keep both"),("dismiss","Dismiss")],
        "conflict": [("keep_newer","Keep the newer"),("keep_older","Keep the older"),("keep_both","Both are true")],
        "duplicate": [("merge","Merge"),("keep_both","Keep both")],
        "forget": [("forget","Forget"),("keep","Keep")],
        "report": [("keep","Keep"),("forget","Forget")],
    ]

    public static func title(_ review: Record) -> String {
        switch review.text("reason") {
        case "update": "Update this memory?"
        case "conflict": "These two disagree"
        case "duplicate": "Same thing twice"
        case "forget": "Still true?"
        default: review.flag("byAgent") ? "An agent reported this" : "Keep this?"
        }
    }
}
