// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum WorkerAction {
    case checks, messages, changes
    case control(resume: Bool)
    case send(String, kind:String, key:String)

    public func change(for worker: Record) throws -> Change {
        let id = worker.text("chatId")
        guard UUID(uuidString:id) != nil else { throw CoreError("Select an available worker.") }
        let root = "/api/chats/" + id
        switch self {
        case .checks:
            guard worker.flag("verification") else { throw CoreError("Choose an independent verifier.") }
            return Change(root + "/verification-checks","GET")
        case .messages: return Change(root + "/agent-messages","GET")
        case .changes:
            guard worker.flag("isolated") else { throw CoreError("This worker shares its workspace.") }
            return Change(root + "/agent-changes","GET")
        case .control(let resume):
            let running = worker.object("run").flag("running") || worker.text("status") == "running"
            guard resume != running else { throw CoreError("Refresh this worker before continuing.") }
            return Change(root + "/agent-control","POST",["action":resume ? "resume" : "stop"])
        case .send(let input,let kind,let key):
            let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !text.isEmpty, text.utf16.count <= 16_000, ["info","request","direction"].contains(kind), !key.isEmpty else {
                throw CoreError("Choose the message type and enter a message.")
            }
            var body: [String:Any] = ["text":text,"kind":kind,"requestKey":key]
            if kind == "direction" {
                guard let revision = worker.number("taskRevision"), revision >= 1 else {
                    throw CoreError("Reload the task before changing its direction.")
                }
                body["expectedRevision"] = revision
            }
            return Change(root + "/agent-messages","POST",body)
        }
    }
}
