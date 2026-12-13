// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum RoutineAction {
    case draft(name:String, prompt:String, schedule:String, date:Date, zone:String)
    case pause, enable, delete, run(String)

    public func change(for row: Record) throws -> Change {
        guard UUID(uuidString:row.id) != nil else { throw CoreError("Select an available item.") }
        if case let .draft(name,prompt,schedule,date,zone) = self {
            guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw CoreError("Name the routine and add instructions.")
            }
            var body: [String:Any] = ["name":name,"profileId":row.id,"prompt":prompt,"timeZone":zone,
                                      "enabled":false,"action":"task"]
            if !row.text("projectId").isEmpty { body["projectId"] = row.text("projectId") }
            if schedule.isEmpty {
                guard date > Date() else { throw CoreError("Choose a future time.") }
                body["kind"] = "once"
                body["runAt"] = ISO8601DateFormatter().string(from:date)
            } else {
                body["kind"] = "cron"
                body["cron"] = schedule
            }
            return Change("/api/agent-routines","POST",body)
        }
        let root = "/api/agent-routines/" + row.id
        guard let revision = row.number("revision"), revision > 0 else { throw CoreError("Refresh before editing.") }
        switch self {
        case .delete: return Change(root,"DELETE",query:["expectedRevision":String(revision)])
        case .pause: return Change(root,"PATCH",["expectedRevision":revision,"enabled":false])
        case .run, .enable:
            guard row.text("action","task") == "task", row.text("kind") != "webhook" else {
                throw CoreError("Review this routine’s scope and approvals in its full details.")
            }
            if case .run(let key) = self { return Change(root+"/run","POST",["requestKey":key]) }
            return Change(root,"PATCH",["expectedRevision":revision,"enabled":true])
        case .draft: throw CoreError("Invalid routine.")
        }
    }
}
