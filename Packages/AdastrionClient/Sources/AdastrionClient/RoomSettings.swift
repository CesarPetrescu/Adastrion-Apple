// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Group chat and thread settings, and starting a thread on a message. Core checks every permission again.
public enum RoomChange {
    /// Only the edited fields (nil = unchanged), in one PATCH at the revision the form was loaded from.
    case details(name: String?, topic: String?)
    case archived(Bool), delete(confirm: String), restore
    case mode(String?), pause(Bool), follow(Bool)
    case thread(Record)

    public static let modes = [("off","Off"),("mention","When tagged"),("suggest","Suggest first"),("answer","Participate")]

    /// The name Core accepts: lower-case letters, digits, - or _.
    public static func slug(_ input: String) -> String {
        let mapped = String(input.trimmingCharacters(in:.whitespacesAndNewlines).lowercased().map {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" ? $0 : "-"
        })
        var name = mapped.replacingOccurrences(of:"-{2,}",with:"-",options:.regularExpression)
        while name.first == "-" || name.first == "_" { name.removeFirst() }
        name = String(name.prefix(80))
        while name.last == "-" { name.removeLast() }
        return name
    }

    public func change(for room: Record, agent: Record = Record()) throws -> Change {
        if case .thread(let message) = self {
            guard UUID(uuidString:message.id) != nil, message.text("roomId") == room.id, room.text("kind") != "thread",
                  room.object("can").flag("post") else { throw CoreError("Threads start on a message in a group chat you can post in.") }
            return Change("/api/room-messages/\(message.id)/thread","POST")
        }
        guard UUID(uuidString:room.id) != nil else { throw CoreError("Group unavailable.") }
        let root = "/api/rooms/" + room.id, can = room.object("can")
        func patch(_ flag: String, _ fields: [String:Any]) throws -> Change {
            guard can.flag(flag), let revision = room.number("revision") else { throw CoreError("Only the chat's creator or the project owner can change this.") }
            return Change(root,"PATCH",fields.merging(["expectedRevision":revision]) { a, _ in a })
        }
        switch self {
        case .details(let input, let topic):
            var fields: [String:Any] = [:]
            if let input {
                let name = Self.slug(input)
                guard name.range(of:"^[a-z0-9][a-z0-9_-]{0,79}$",options:.regularExpression) != nil else {
                    throw CoreError("Use lower-case letters, digits, - or _.")
                }
                fields["title"] = name
            }
            if let topic { fields["topic"] = String(topic.prefix(500)) }
            guard !fields.isEmpty else { throw CoreError("Nothing changed.") }
            return try patch("rename",fields)
        case .archived(let on): return try patch("archive",["archived":on])
        case .delete(let confirm):
            guard can.flag("delete") else { throw CoreError("Only the chat's creator or the project owner can delete it.") }
            let thread = room.text("kind") == "thread"
            guard thread || confirm.trimmingCharacters(in:.whitespaces) == room.text("title") else {
                throw CoreError("The name did not match: nothing was deleted.")
            }
            return Change(root,"DELETE",["confirm":thread ? "" : room.text("title")])
        case .restore:
            guard can.flag("restore") else { throw CoreError("Only the project owner can restore it.") }
            return Change(root + "/restore","POST")
        case .mode(let mode):
            guard agent.object("can").flag("configure"), let revision = agent.number("revision") else {
                throw CoreError("Only the project owner or the chat's creator can change the agent.")
            }
            guard mode == nil || Self.modes.contains(where: { $0.0 == mode }) else { throw CoreError("Choose a mode.") }
            return Change(root + "/agent","PATCH",["expectedRevision":revision,"mode":mode ?? NSNull()])
        case .pause(let on):
            guard on || can.flag("brakeOff") else { throw CoreError("The person who paused, the chat's creator or the owner can resume.") }
            return Change(root + "/brake","PUT",["on":on])
        case .follow(let on): return Change(root + "/prefs","PATCH",["followed":on])
        case .thread: throw CoreError("Invalid change.")
        }
    }
}
