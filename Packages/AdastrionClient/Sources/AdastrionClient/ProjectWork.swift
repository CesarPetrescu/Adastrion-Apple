// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The project Board: agent work from the project's group chats, by column.
public enum Board {
    public static let columns = [("offered","Offered"),("queued","Queued"),("working","Working"),
                                 ("needs_input","Needs input"),("review","Review"),("done","Done")]

    public static func path(_ project: String) throws -> String {
        guard UUID(uuidString:project) != nil else { throw CoreError("Project unavailable.") }
        return "/api/projects/\(project)/work-items"
    }

    /// Board order; Review only when it has items, declined offers left out.
    public static func sections(_ board: Record) -> [(id: String, title: String, items: [Record])] {
        let found = Dictionary(board.records("columns").map { ($0.text("column"), $0.records("items")) }) { a, _ in a }
        return columns.compactMap { id, title in
            let items = (found[id] ?? []).filter { $0.text("state") != "declined" }
            return id == "review" && items.isEmpty ? nil : (id, title, items)
        }
    }

    public static func agents(_ board: Record) -> String {
        let strip = board.object("agents")
        let working = strip.records("working").map { "\($0.text("profileName","Agent")) on #\($0.number("number") ?? 0)" }
        let next = strip.records("next").map { "\($0.text("profileName","Agent")) on #\($0.number("number") ?? 0)" }
        return [working.isEmpty ? "" : "Working: " + working.joined(separator:", "),
                next.isEmpty ? "" : "Next: " + next.joined(separator:", ")].filter { !$0.isEmpty }.joined(separator:" · ")
    }

    public static func status(_ item: Record) -> String {
        let words = { (key: String) in item.text(key).replacingOccurrences(of:"_",with:" ") }
        switch item.text("state") {
        case "proposed": return "Offered"
        case "queued": return item.text("aheadName").isEmpty ? "Queued" : "Queued after " + item.text("aheadName")
        case "next": return "Next"
        case "working": return "Working"
        case "waiting": return item.text("waitReason").isEmpty ? "Waiting" : "Waiting · " + words("waitReason")
        case "needs_input":
            switch item.text("needs") {
            case "question", "ask": return "Needs an answer"
            case "write_approval": return "Wants to change files"
            case "budget": return "Budget reached"
            default: return "Needs input"
            }
        case "review": return "Ready to check"
        case "done": return item.flag("verified") || item.text("resultMessageId").isEmpty ? "Done" : "Done · unverified"
        case "failed": return item.text("reason").isEmpty ? "Failed" : "Failed · " + words("reason")
        case "cancelled": return item.text("endedByName").isEmpty ? "Stopped" : "Stopped by " + item.text("endedByName")
        default: return words("state").capitalized
        }
    }

    /// The priority that puts `item` ahead of every other queued item in its lane (read-only and changing work queue
    /// separately). Pass the whole Queued column, not a filtered view. nil when it is already ahead, or when the lane's
    /// top is Core's maximum (100) and no legal priority passes it.
    public static func front(_ item: Record, in queued: [Record]) -> Int? {
        let lane = queued.filter { $0.id != item.id && $0.text("mode") == item.text("mode") }.compactMap { $0.number("priority") }
        guard let top = lane.max(), (item.number("priority") ?? 0) <= top, top < 100 else { return nil }
        return top + 1
    }
}

/// One control on a work item, sent at the revision the viewer saw; Core answers 409 when it moved.
public enum BoardAction {
    case start, dismiss, stop, retry, allowChanges, keepReadOnly, proceed, askToStop, notHelpful
    case answer(String)
    case front(Int)

    public func change(for item: Record, key: String = UUID().uuidString) throws -> Change {
        guard UUID(uuidString:item.id) != nil, let revision = item.number("revision") else { throw CoreError("Refresh the Board and try again.") }
        let can = item.object("can")
        let root = "/api/work-items/" + item.id
        func control(_ flag: String, _ action: String, _ text: String? = nil) throws -> Change {
            guard can.flag(flag) else { throw CoreError("This action is no longer available.") }
            var body: [String:Any] = ["action":action,"expectedRevision":revision,"requestKey":key]
            body["text"] = text
            return Change(root + "/control","POST",body)
        }
        switch self {
        case .start:
            guard can.flag("accept") else { throw CoreError("This offer can no longer be started.") }
            return Change(root + "/accept","POST",["requestKey":key])
        case .dismiss:
            guard can.flag("dismiss") else { throw CoreError("This offer can no longer be dismissed.") }
            return Change(root + "/dismiss","POST",[:])
        case .stop: return try control("stop","stop")
        case .retry: return try control("retry","retry")
        case .allowChanges: return try control("allowWrite","allow_write")
        case .keepReadOnly: return try control("allowWrite","deny_write")
        case .proceed: return try control("continue","continue")
        case .answer(let text):
            let reply = text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !reply.isEmpty else { throw CoreError("Write an answer.") }
            return try control("answer","answer",reply)
        case .askToStop:
            guard can.flag("askToStop") else { throw CoreError("Only members can ask to stop this work.") }
            return Change(root + "/ask-to-stop","POST",[:])
        case .notHelpful:
            guard can.flag("notHelpful") else { throw CoreError("This result can no longer be marked.") }
            return Change(root + "/not-helpful","POST",[:])
        case .front(let priority):
            guard can.flag("bump"), item.text("state") == "queued" || item.text("state") == "next" else {
                throw CoreError("Only the project owner can move queued work.")
            }
            return Change(root + "/priority","PATCH",["priority":priority,"expectedRevision":revision])
        }
    }
}
