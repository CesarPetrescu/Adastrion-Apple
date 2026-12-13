// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum ChatCommand {
    case start(String, tokens:Int, turns:Int)
    case pause, resume, cancel
    case regenerate(requestKey:String)

    public func change(for response: Record, expected id: String) throws -> Change {
        let chat = response.object("chat")
        guard UUID(uuidString:id) != nil, chat.id == id, !chat.isCode, !chat.managed else {
            throw CoreError("Select an eligible server conversation.")
        }
        let root = "/api/chats/\(id)"
        let running = response.object("run").flag("running") || chat.text("status") == "running"
        if case .regenerate(let key) = self {
            let option = response.object("regenerate")
            guard !running, option.flag("available"), !option.text("entryId").isEmpty,
                  let revision = chat.number("historyRevision"), revision >= 0 else {
                throw CoreError("The latest answer can’t be regenerated. Reload the conversation.")
            }
            return Change(root+"/regenerate","POST",["entryId":option.text("entryId"),"requestKey":key,"expectedHistoryRevision":revision])
        }
        guard chat.text("mode") == "agent", chat.text("agentProfileId").isEmpty, chat.text("parentChatId").isEmpty
        else { throw CoreError("Set the goal in a standalone Agent conversation.") }
        let goal = response.object("goal")
        let finished = goal.id.isEmpty || ["complete","cancelled"].contains(goal.text("status"))
        if case .start(let objective,let tokens,let turns) = self {
            let text = objective.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !running, finished, !text.isEmpty, text.count <= 8000, (1...5_000_000_000).contains(tokens),
                  (1...1_000_000).contains(turns) else { throw CoreError("Review the objective and limits, and wait for any active run.") }
            return Change(root+"/goal","POST",["objective":text,"turnLimit":turns,"tokenBudget":tokens])
        }
        guard !finished, UUID(uuidString:goal.id) != nil, goal.text("chatId") == id else {
            throw CoreError("The goal is no longer active.")
        }
        let action: String
        switch self {
        case .pause: action = "pause"
        case .resume where !running: action = "resume"
        case .cancel: action = "cancel"
        default: throw CoreError("Refresh this goal before continuing.")
        }
        return Change(root+"/goal/"+action,"POST",["goalId":goal.id])
    }
}

public extension Record {
    func archiveChange() throws -> Change {
        guard isCode, !managed, UUID(uuidString:id) != nil else { throw CoreError("Select an independent Code session.") }
        return Change("/api/code/sessions/" + id, "PATCH", ["archived":!archived])
    }
}
