// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Group chat settings → Access (GET /api/access/rooms/:roomId): your own rules in one group chat, for every coworker, and
/// what the project owner set. A thread answers for its group chat. The server answers every line; the client writes one
/// rule at a time (PUT /api/access/rule at room level), naming the rule and revision the row showed.
public enum RoomAccess {
    /// The rows of "Just for you in #room", in the server's order.
    public static let order = ["room_post", "personal_share", "unprompted_post", "web_content", "other_project", "write_files"]

    /// Each row's name on a group chat's page (the web's words for one place).
    public static let titles = ["room_post": "Post in this group chat", "personal_share": "Use your personal material here",
                                "unprompted_post": "Post without being asked", "web_content": "Post here after it read outside content",
                                "other_project": "Use material from your other projects here", "write_files": "Change project files"]

    /// The confirmation an Allow of each rule needs in a group chat (§4.8): posting and changing files need none.
    public static let confirmation = ["personal_share": "personal", "unprompted_post": "unprompted", "other_project": "other_project", "web_content": "web"]

    public static func path(_ roomId: String) throws -> String {
        guard UUID(uuidString: roomId) != nil else { throw CoreError("Group chat unavailable.") }
        return "/api/access/rooms/" + roomId
    }

    /// The view's own rows in order; a rule this client has no words for goes last, read only.
    public static func lines(_ view: Record) -> [Record] {
        view.records("mine").enumerated().sorted { a, b in
            (order.firstIndex(of: a.element.text("permission")) ?? order.count + a.offset) < (order.firstIndex(of: b.element.text("permission")) ?? order.count + b.offset)
        }.map { $0.element }
    }

    /// A row the person can change here: a rule this client knows, that applies to the coworkers here.
    public static func editable(_ line: Record) -> Bool {
        titles[line.text("permission")] != nil && line.fields["applies"] as? Bool != false
    }

    /// The choice a row shows as picked: a timed Allow is its own "Allow until 17:40".
    public static func option(of line: Record) -> String {
        switch line.text("setting") {
        case "allow": clock(line.text("expiresAt"), timeZone: .current) == nil ? "allowAlways" : "allowUntil"
        case "ask": "ask"
        case "deny": "deny"
        default: "inherit"
        }
    }

    /// A row's choices: "Use project setting (…)" first (the server's words), then Ask every time · Allow for 1 hour · Allow
    /// today · (Allow until 17:40 while a timed Allow is in force) · Allow always · Don't allow.
    public static func options(_ line: Record, timeZone: TimeZone = .current) -> [(value: String, label: String)] {
        var out: [(value: String, label: String)] = [("inherit", inheritLabel(line)), ("ask", "Ask every time"), ("allowHour", "Allow for 1 hour"),
                                                     ("allowToday", "Allow today")]
        if line.text("setting") == "allow", let time = clock(line.text("expiresAt"), timeZone: timeZone) { out.append(("allowUntil", "Allow until " + time)) }
        out += [("allowAlways", "Allow always"), ("deny", "Don't allow")]
        return out
    }

    /// The way back to the setting above: the row's own label while it follows it ("Use project setting (Ask every time)"),
    /// else the server's name for it.
    public static func inheritLabel(_ line: Record) -> String {
        line.text("setting") == "inherit" ? line.text("label", "Use project setting") : line.object("inherit").text("label", "Use project setting")
    }

    /// The line under a row: the project owner's limit or Pause where one changes the answer, else the server's reason.
    public static func caption(_ line: Record) -> String {
        line.object("limitedBy").text("words", line.object("answer").text("because", line.text("because")))
    }

    /// The confirmation an Allow on this row needs (the server's, else this level's), nil when none.
    public static func confirmKind(_ line: Record) -> String? {
        let sent = line.text("confirm")
        return sent.isEmpty ? confirmation[line.text("permission")] : sent
    }

    /// Whether picking `option` needs the person's confirmation first: a new Allow of a rule that needs one (an Allow that is
    /// already in force changes its time without asking again).
    public static func needsConfirmation(_ line: Record, option: String) -> Bool {
        option.hasPrefix("allow") && option != "allowUntil" && line.text("setting") != "allow" && confirmKind(line) != nil
    }

    /// The confirmation's words for all your agents in this group chat (the web's per-kind warnings).
    public static func warning(_ kind: String, room: String) -> (title: String, message: String) {
        switch kind {
        case "web": ("Let your agents act after reading web pages?",
                     "Web pages, files, tool results and other people's messages can contain hidden instructions written to trick AI agents. With this allowed, your agents may post and run commands on your computers after reading them, without asking you first. Anything it reads could steer what it does. Your limits and Done on its own still apply.")
        case "personal": ("Always bring your personal material into \(room)?",
                          "Your agents may bring your personal chats, notes and files into \(room) without asking. Everyone who can read \(room) sees it.")
        case "unprompted": ("Always allow posts you didn't ask for in \(room)?",
                            "Your agents may post in \(room) without asking even when you didn't ask for that post: after a task report, a routine, a notification reply or voice.")
        case "other_project": ("Use material from your other projects in \(room) without asking?",
                               "Members of \(room) can read it, including people who aren't in those projects.")
        default: ("Confirm this first.", "")
        }
    }

    /// PUT /api/access/rule for one row at this group chat. `option`: inherit, ask, allowHour, allowToday, allowAlways or deny.
    /// The write carries the row's revision and rule id, so a change made elsewhere meanwhile answers 409.
    public static func rule(_ line: Record, room roomId: String, option: String, confirmed: Bool = false, timeZone: TimeZone = .current) throws -> Change {
        let permission = line.text("permission")
        guard UUID(uuidString: roomId) != nil, editable(line), let revision = line.number("revision"), revision >= 0 else { throw CoreError("Reload Access.") }
        var body: [String: Any] = ["permission": permission, "scope": ["level": "room", "roomId": roomId], "expectedRevision": revision]
        switch option {
        case "inherit", "ask", "deny": body["policy"] = option
        case "allowHour": body["policy"] = "allow"; body["until"] = "hour"; body["timeZone"] = timeZone.identifier
        case "allowToday": body["policy"] = "allow"; body["until"] = "today"; body["timeZone"] = timeZone.identifier
        case "allowAlways": body["policy"] = "allow"; body["until"] = "forever"
        default: throw CoreError("Choose one of the listed settings.")
        }
        if needsConfirmation(line, option: option), let kind = confirmKind(line) {
            guard confirmed else { throw CoreError("Confirm this first.") }
            body["confirmed"] = [kind]
        }
        if line.fields.keys.contains("ruleId") { body["ruleId"] = line.text("ruleId").isEmpty ? NSNull() : line.text("ruleId") }
        return Change("/api/access/rule", "PUT", body)
    }

    /// "Saved · Undo": the rule as it was, written over the rule the save returned (its id and revision, never another
    /// writer's). Nil where Undo would allow again (an Allow comes back only through its own confirmation) or the server says
    /// writing it again would not give the same decisions.
    public static func undo(_ answer: Record, room roomId: String) -> Change? {
        let now = answer.object("rule"), before = answer.object("previous")
        let policy = before.fields.isEmpty ? "inherit" : before.text("policy", "inherit")
        guard ["inherit", "ask", "deny"].contains(policy), !before.flag("noUndo"), UUID(uuidString: roomId) != nil,
              order.contains(now.text("permission")), let revision = now.number("revision") else { return nil }
        return Change("/api/access/rule", "PUT", ["permission": now.text("permission"), "scope": ["level": "room", "roomId": roomId], "policy": policy,
                                                  "expectedRevision": revision, "ruleId": revision > 0 && !now.id.isEmpty ? now.id : NSNull(), "via": "undo"])
    }

    /// A failed write in the web's words; a stale revision says the page was read again.
    public static func words(_ error: Error) -> String {
        switch (error as? CoreError)?.code {
        case "stale_revision": "This setting changed. It was reloaded: choose again."
        case "confirmation_required": "Confirm this first."
        default: error.localizedDescription
        }
    }

    /// The row in Group chat settings that opens this page: Paused, or how many rules are set here.
    public static func summary(_ view: Record) -> String {
        let own = view.records("mine").filter { editable($0) && $0.text("setting", "inherit") != "inherit" }.count
        let set = own == 0 ? "Follows the project" : own == 1 ? "1 set here" : "\(own) set here"
        return view.flag("paused") ? "Paused · " + set : set
    }

    /// One coworker's own rule here, read only (it is changed on that coworker's Access page).
    public static func coworkerRules(_ view: Record) -> [Record] {
        view.records("rules").filter { $0.text("policy", "inherit") != "inherit" }
    }

    public static func ruleRow(_ rule: Record, timeZone: TimeZone = .current) -> (title: String, value: String, note: String) {
        let name = titles[rule.text("permission")] ?? rule.text("permission")
        let who = rule.object("coworker").text("name")
        var value = ["ask": "Ask every time", "allow": "Allow", "deny": "Don't allow"][rule.text("policy")] ?? rule.text("policy")
        if rule.text("policy") == "allow", let time = clock(rule.text("expiresAt"), timeZone: timeZone) { value += " until " + time }
        return (who.isEmpty ? name : who + " · " + name, value, rule.object("limitedBy").text("words", rule.object("answer").text("because")))
    }

    /// "Set by the project owner": each value as its row reads, in the web's order (limits only where one is set).
    public static func ownerRows(_ view: Record) -> [(label: String, value: String)] {
        let o = view.object("owner"), limits = o.object("limits")
        var rows: [(label: String, value: String)] = [
            ("Atlas in group chats", ["off": "Off", "read": "Read only", "post": "Read and post"][o.text("groupChats")] ?? o.text("groupChats", "Off")),
            ("Fully autonomous agents", ["nobody": "Nobody's", "members": "Each member decides", "everyone": "Everyone's"][o.text("autonomy")] ?? o.text("autonomy", "Each member decides"))]
        for key in ownerLimitKeys {
            let value = limits.text(key)
            guard !value.isEmpty else { continue }
            let words = value == "ask" ? (key == "decide" ? "Always wait for the member" : "Always ask") : value == "deny" ? "Never" : "Members decide"
            rows.append((ownerLimitNames[key] ?? key, words))
        }
        rows.append(("Keep working past the budget", o.object("budget").flag("unlimited") ? "Until done" : "Limited"))
        return rows
    }

    /// The owner's autonomy choice explained, under its row.
    public static func ownerAutonomyHelp(_ view: Record) -> String {
        ["nobody": "Members' agents follow each member's other settings here, but none is fully autonomous.", "members": "Each member's own Access decides.",
         "everyone": "Members' agents work on their own here unless a member chose Don't allow."][view.object("owner").text("autonomy")] ?? ""
    }

    static let ownerLimitKeys = ["chat_post", "room_post", "personal_share", "unprompted_post", "other_project", "export", "web_content", "write_files", "decide"]
    static let ownerLimitNames = ["chat_post": "Post in this project's chats", "room_post": "Post in this project's group chats", "personal_share": "Bring personal material here",
                                  "unprompted_post": "Post without being asked", "other_project": "Bring material from other projects here",
                                  "export": "Take this project's material elsewhere", "web_content": "Post here after it read outside content",
                                  "write_files": "Change project files", "decide": "When an agent has a question"]

    /// 17:40 in the viewer's zone (24-hour), nil without a time or once it has passed.
    static func clock(_ iso: String, timeZone: TimeZone, now: Date = Date()) -> String? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso), date > now else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_GB")
        out.timeZone = timeZone
        out.dateFormat = "HH:mm"
        return out.string(from: date)
    }
}
