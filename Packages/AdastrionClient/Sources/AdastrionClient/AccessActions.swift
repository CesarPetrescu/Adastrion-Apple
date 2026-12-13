// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Settings → Access: your defaults for every coworker. The server answers every line's words; the client only writes.
public enum AccessAction {
    /// `option`: ask, allowHour, allowToday, allowAlways, deny or inherit. An Allow that needs a confirmation sends it only
    /// when the person confirmed it here.
    case rule(Record, option: String, confirmed: Bool)
    case pause(Bool, revision: Int), retention(Int, revision: Int)

    public func change() throws -> Change {
        switch self {
        case let .pause(on,revision): return Change("/api/access/pause","PUT",["paused":on,"expectedRevision":revision])
        case let .retention(days,revision):
            guard [1,7,30].contains(days) else { throw CoreError("Choose 1, 7 or 30 days.") }
            return Change("/api/access/files","PUT",["retentionDays":days,"expectedRevision":revision])
        case let .rule(line,option,confirmed):
            let permission = line.text("permission")
            guard Self.options(permission).contains(where: { $0.value == option }) || option == "inherit",
                  let revision = line.number("revision") else { throw CoreError("Reload Access.") }
            var body: [String:Any] = ["permission":permission,"scope":["level":"account"],"expectedRevision":revision]
            switch option {
            case "allowHour": body["policy"] = "allow"; body["until"] = "hour"; body["timeZone"] = TimeZone.current.identifier
            case "allowToday": body["policy"] = "allow"; body["until"] = "today"; body["timeZone"] = TimeZone.current.identifier
            case "allowAlways", "allow": body["policy"] = "allow"; body["until"] = "forever"
            default: body["policy"] = option
            }
            if Self.needsConfirmation(line, option: option), let need = Self.confirmation[permission] {
                guard confirmed else { throw CoreError("Confirm this first.") }
                body["confirmed"] = [need]
            }
            return Change("/api/access/rule","PUT",body)
        }
    }

    /// Whether choosing `option` on `line` needs the person's confirmation: an Allow that needs one, unless the line already
    /// allows (Core asks again only when the Allow is new, so a timed Allow made permanent goes straight through).
    public static func needsConfirmation(_ line: Record, option: String) -> Bool {
        option.hasPrefix("allow") && confirmation[line.text("permission")] != nil && line.text("setting") != "allow"
    }

    /// The confirmation an Allow of each permission needs (§4.8).
    public static let confirmation = ["personal_share":"personal","unprompted_post":"unprompted","other_project":"other_project",
                                      "web_content":"web","code_work":"computer","unprompted_code":"computer_unprompted"]

    public static let titles = ["chat_post":"Post in your chats","room_post":"Post in group chats","personal_share":"Include your personal material",
        "unprompted_post":"Post things it starts on its own","other_project":"Use material from your other projects",
        "web_content":"Act after reading web pages","code_work":"Work on your computers","unprompted_code":"Computer work it starts on its own",
        "write_files":"Change project files","save_files":"Save files without your review","decide":"Decide instead of asking you",
        "chat_read":"Read your chats"]

    /// The choices on a rule's row, in the web's words.
    public static func options(_ permission: String) -> [(value: String, label: String)] {
        switch permission {
        case "chat_read": return [("allow","On"),("deny","Off")]
        case "decide": return [("ask","Wait for me"),("allowHour","Decide and tell me for 1 hour"),("allowToday","Decide and tell me today"),("allowAlways","Decide and tell me")]
        case "save_files": return [("ask","Ask before saving"),("allowHour","Save without review for 1 hour"),("allowToday","Save without review today"),
                                   ("allowAlways","Save without review"),("deny","Don't save files")]
        default: return [("ask","Ask"),("allowHour","Allow for 1 hour"),("allowToday","Allow today"),("allowAlways","Allow always"),("deny","Don't allow")]
        }
    }

    /// The option a line's stored setting is (a timed Allow reads as Allow today; the server's label says until when).
    public static func option(of line: Record) -> String {
        switch line.text("setting") {
        case "allow": line.text("permission") == "chat_read" ? "allow" : line.text("expiresAt").isEmpty ? "allowAlways" : "allowToday"
        case let value: value
        }
    }
}
