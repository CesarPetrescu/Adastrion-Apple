// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct GroupFeed {
    public private(set) var messages: [Record] = []
    public private(set) var hasBefore = false
    public private(set) var read = 0
    public init() {}

    public mutating func receive(_ page: Record, in room: String, older: Bool = false) throws {
        let batch = page.records("messages")
        guard UUID(uuidString:room) != nil, page.fields["messages"] != nil,
              batch.allSatisfy({ $0.text("roomId") == room && UUID(uuidString:$0.id) != nil && ($0.number("seq") ?? 0) > 0 })
        else { throw CoreError("Reload the group conversation.") }
        if !older, let last = messages.last?.number("seq"), let start = batch.first?.number("seq"), start > last + 1 {
            messages.removeAll()
        }
        if older || messages.isEmpty || !page.flag("hasBefore") { hasBefore = page.flag("hasBefore") }
        var rows = Dictionary(uniqueKeysWithValues:messages.map { ($0.id,$0) })
        for item in batch { rows[item.id] = item }
        messages = rows.values.sorted { ($0.number("seq") ?? 0) < ($1.number("seq") ?? 0) }
        read = max(read,page.number("read") ?? 0)
    }
}

public enum GroupAction {
    case message(String, reply: Record?, file: Record?, key: String)
    case edit(Record, String)
    case delete(Record)
    case pin(Record)
    case notifications(String)
    case archive

    public func change(for room: Record, account: String) throws -> Change {
        let can = room.object("can")
        guard UUID(uuidString:room.id) != nil, !account.isEmpty else { throw CoreError("Choose a group chat.") }
        let root = "/api/rooms/" + room.id
        func path(_ message: Record) throws -> String {
            guard message.text("roomId") == room.id, UUID(uuidString:message.id) != nil,
                  message.text("deletedAt").isEmpty, message.text("senderKind") != "service" else {
                throw CoreError("This message is unavailable.")
            }
            return "/api/room-messages/" + message.id
        }
        func checked(_ input: String, attachment: Bool) throws -> String {
            guard can.flag("post"), input.utf16.count <= 16_000,
                  attachment || !input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw CoreError("Check your message and posting permissions.")
            }
            return input
        }
        switch self {
        case .message(let body,let reply,let file,let key):
            guard !key.isEmpty else { throw CoreError("Start a new message.") }
            var fields: [String:Any] = ["body":try checked(body,attachment:file != nil),"requestKey":key]
            if let reply { _ = try path(reply); fields["replyToId"] = reply.id }
            if let file {
                guard file.text("roomId") == room.id, UUID(uuidString:file.id) != nil,
                      file.text("state") == "staged", file.text("uploaderId") == account else {
                    throw CoreError("Attach the file again in this group.")
                }
                fields["fileIds"] = [file.id]
            }
            return Change(root + "/messages","POST",fields)
        case .edit(let row,_), .delete(let row):
            guard row.text("senderKind") == "person", row.text("senderId") == account else {
                throw CoreError("You can only change your own posts.")
            }
            if case .edit(_,let text) = self {
                return Change(try path(row),"PATCH",["body":try checked(text,attachment:!row.records("files").isEmpty)])
            }
            return Change(try path(row),"DELETE")
        case .pin(let row):
            guard can.flag("pin") else { throw CoreError("You cannot change pins here.") }
            let target = try path(row) + "/pin"
            return row.flag("pinned") ? Change(target,"DELETE") : Change(target,"PUT",["agentContext":false])
        case .notifications(let level):
            guard ["off","mentions","all"].contains(level) else { throw CoreError("Choose a notification level.") }
            return Change(root + "/prefs","PATCH",["level":level])
        case .archive:
            guard can.flag("archive"), let revision = room.number("revision") else {
                throw CoreError("Reload this group and check permissions.")
            }
            return Change(root,"PATCH",["expectedRevision":revision,"archived":room.text("archivedAt").isEmpty])
        }
    }
}
