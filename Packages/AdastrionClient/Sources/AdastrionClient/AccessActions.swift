// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Settings → Access and its places. The server answers every line's words; the client only writes, each write against the
/// revision the screen read.
public enum AccessAction {
    /// `option`: ask, allowHour, allowToday, allowAlways, deny or inherit. An Allow that needs a confirmation sends it only
    /// when the person confirmed it here.
    case rule(Record, option: String, confirmed: Bool)
    /// A line of one place's page: `scope` is that place (`level` and its id), `coworker` whom the line is for.
    case place(Record, scope: [String:String], coworker: [String:String]?, option: String, confirmed: Bool)
    /// A rule listed as an exception, changed where it is and for whom it is.
    case exception(Record, option: String, confirmed: Bool)
    /// Rules back to what is in force around them.
    case reset([Record])
    /// Fully autonomous, for all agents (`coworker` nil) or one: inherit (a coworker only), onHour, onToday, onAlways or off.
    case autonomy(Record, coworker: String?, option: String, confirmed: Bool)
    /// One limit (dailyTokens, postsPerHour or commandsPerHour): inherit (a coworker only), limit with `limit`, or unlimited.
    case cap(String, setting: String, limit: Int?, revision: Int, coworker: String?)
    /// A project owner's setting: autonomy, groupChats, or one limit's key, with its value.
    case owner(project: String, key: String, value: String, revision: Int, confirmed: Bool)
    case pause(Bool, revision: Int), retention(Int, revision: Int)
    /// A coworker's logins: kept on the server, never shown back.
    case addLogin(coworker: String, name: String, kind: String, username: String, site: String, note: String, secret: String)
    case replaceLogin(Record, secret: String), removeLogin(Record)

    public func change() throws -> Change {
        switch self {
        case let .pause(on,revision): return Change("/api/access/pause","PUT",["paused":on,"expectedRevision":revision])
        case let .retention(days,revision):
            guard [1,7,30].contains(days) else { throw CoreError("Choose 1, 7 or 30 days.") }
            return Change("/api/access/files","PUT",["retentionDays":days,"expectedRevision":revision])
        case let .rule(line,option,confirmed):
            var body = try Self.body(line, option: option, confirmed: confirmed)
            body["scope"] = ["level":"account"]
            return Change("/api/access/rule","PUT",body)
        case let .place(line,scope,coworker,option,confirmed):
            guard Self.valid(scope), coworker.map(Self.valid) ?? true, line.fields["applies"] as? Bool != false else { throw CoreError("This rule is not available here.") }
            var body = try Self.body(line, option: option, confirmed: confirmed)
            body["scope"] = scope
            if let coworker { body["coworker"] = coworker }
            // a rule the page showed is changed by its id; one removed meanwhile is made again at its old revision
            let revision = line.number("revision") ?? 0
            if revision == 0 || !line.text("ruleId").isEmpty { body["ruleId"] = revision > 0 ? line.text("ruleId") : NSNull() }
            return Change("/api/access/rule","PUT",body)
        case let .exception(rule,option,confirmed):
            guard UUID(uuidString:rule.id) != nil, let scope = Self.scope(of: rule) else { throw CoreError("Reload Access.") }
            var body = try Self.body(rule, option: option, confirmed: confirmed)
            body["scope"] = scope
            body["ruleId"] = rule.id
            let who = rule.object("coworker").fields.filter { ["profileId","projectAgentOf"].contains($0.key) }
            if !who.isEmpty { body["coworker"] = who }
            return Change("/api/access/rule","PUT",body)
        case .reset(let rules):
            guard !rules.isEmpty, rules.count <= 500 else { throw CoreError("Choose the rules to reset.") }
            let list = try rules.map { r -> [String:Any] in
                guard UUID(uuidString:r.id) != nil, let revision = r.number("revision") else { throw CoreError("Reload Access.") }
                return ["id":r.id,"expectedRevision":revision]
            }
            return Change("/api/access/rules/reset","POST",["rules":list])
        case let .autonomy(line,coworker,option,confirmed):
            var body: [String:Any] = ["expectedRevision":line.number("revision") ?? 0]
            if let coworker {
                guard UUID(uuidString:coworker) != nil else { throw CoreError("Reload Access.") }
                body["coworker"] = ["profileId":coworker]
            }
            switch option {
            case "onHour": body["setting"] = "on"; body["until"] = "hour"; body["timeZone"] = TimeZone.current.identifier
            case "onToday": body["setting"] = "on"; body["until"] = "today"; body["timeZone"] = TimeZone.current.identifier
            case "onAlways": body["setting"] = "on"; body["until"] = "forever"
            case "off": body["setting"] = "off"
            case "inherit" where coworker != nil: body["setting"] = "inherit"
            default: throw CoreError("Choose a setting.")
            }
            if confirmed { body["confirmed"] = ["autonomy"] } else if option.hasPrefix("on") { throw CoreError("Confirm this first.") }
            return Change("/api/access/autonomy","PUT",body)
        case let .cap(key,setting,limit,revision,coworker):
            guard let range = Self.capRange[key] else { throw CoreError("Choose a limit.") }
            var value: [String:Any] = ["setting":setting]
            switch setting {
            case "limit":
                guard let limit, range.contains(limit) else { throw CoreError("Enter \(range.lowerBound.formatted()) to \(range.upperBound.formatted()).") }
                value["limit"] = limit
            case "unlimited": break
            case "inherit" where coworker != nil: break
            default: throw CoreError("Choose a limit.")
            }
            var body: [String:Any] = [key:value,"expectedRevision":revision]
            if let coworker {
                guard UUID(uuidString:coworker) != nil else { throw CoreError("Reload Access.") }
                body["coworker"] = ["profileId":coworker]
            }
            return Change("/api/access/caps","PUT",body)
        case let .owner(project,key,value,revision,confirmed):
            guard UUID(uuidString:project) != nil else { throw CoreError("Reload Access.") }
            var body: [String:Any] = ["expectedRevision":revision]
            switch key {
            case "autonomy" where ["nobody","members","everyone"].contains(value): body["autonomy"] = value
            case "groupChats" where ["off","read","post"].contains(value): body["groupChats"] = value
            case _ where Self.ownerLimits.contains(key) && ["members","ask","deny"].contains(value): body["limits"] = [key:value]
            default: throw CoreError("Choose a setting.")
            }
            if let need = Self.ownerConfirmation(key, value) {
                guard confirmed else { throw CoreError("Confirm this first.") }
                body["confirmed"] = [need]
            }
            return Change("/api/access/projects/\(project)/owner","PUT",body)
        case let .addLogin(coworker,name,kind,username,site,note,secret):
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard UUID(uuidString:coworker) != nil else { throw CoreError("Reload Access.") }
            guard !name.isEmpty, name.count <= 80 else { throw CoreError("Name the login (up to 80 characters).") }
            guard ["api_key","password","token"].contains(kind) else { throw CoreError("Choose what kind of login this is.") }
            guard !secret.isEmpty, secret.count <= 8192 else { throw CoreError("Enter the secret.") }
            var body: [String:Any] = ["name":name,"kind":kind,"value":secret,"confirmedNotMine":true,"requestKey":UUID().uuidString]
            for (field,text,limit) in [("username",kind == "password" ? username : "",200),("site",site,300),("note",note,500)] {
                let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
                guard text.count <= limit else { throw CoreError("Shorten the \(field).") }
                if !text.isEmpty { body[field] = text }
            }
            return Change("/api/access/coworkers/\(coworker)/logins","POST",body)
        case let .replaceLogin(login,secret):
            guard UUID(uuidString:login.id) != nil, let revision = login.number("revision") else { throw CoreError("Reload the logins.") }
            guard !secret.isEmpty, secret.count <= 8192 else { throw CoreError("Enter the new secret.") }
            return Change("/api/access/logins/" + login.id,"PATCH",["value":secret,"expectedRevision":revision])
        case .removeLogin(let login):
            guard UUID(uuidString:login.id) != nil else { throw CoreError("Reload the logins.") }
            return Change("/api/access/logins/" + login.id,"DELETE")
        }
    }

    /// The rule fields every write shares: the permission, the policy the option means, the revision, and the confirmation.
    private static func body(_ line: Record, option: String, confirmed: Bool) throws -> [String:Any] {
        let permission = line.text("permission")
        guard options(permission).contains(where: { $0.value == option }) || option == "inherit",
              let revision = line.number("revision") else { throw CoreError("Reload Access.") }
        var body: [String:Any] = ["permission":permission,"expectedRevision":revision]
        switch option {
        case "allowHour": body["policy"] = "allow"; body["until"] = "hour"; body["timeZone"] = TimeZone.current.identifier
        case "allowToday": body["policy"] = "allow"; body["until"] = "today"; body["timeZone"] = TimeZone.current.identifier
        case "allowAlways", "allow": body["policy"] = "allow"; body["until"] = "forever"
        default: body["policy"] = option
        }
        if needsConfirmation(line, option: option) {
            guard confirmed else { throw CoreError("Confirm this first.") }
            body["confirmed"] = [need(line)]
        }
        return body
    }

    private static func need(_ line: Record) -> String { line.text("confirm", confirmation[line.text("permission")] ?? "") }
    private static let scopeKeys = ["project":"projectId","room":"roomId","chat":"chatId","session":"chatId","device":"deviceId","task":"taskId","item":"itemId"]

    private static func valid(_ ids: [String:String]) -> Bool {
        ids.allSatisfy { $0.key == "level" || UUID(uuidString:$0.value) != nil }
    }

    /// Where a listed rule is, as a write names it.
    static func scope(of rule: Record) -> [String:String]? {
        let level = rule.text("level")
        if ["account","coworker"].contains(level) { return ["level":level] }
        guard let key = scopeKeys[level], UUID(uuidString:rule.text("scopeId")) != nil else { return nil }
        return ["level":level,key:rule.text("scopeId")]
    }

    /// Whether choosing `option` needs the person's confirmation: an Allow that needs one, unless the line already allows
    /// (Core asks again only when the Allow is new, so a timed Allow made permanent goes straight through).
    public static func needsConfirmation(_ line: Record, option: String) -> Bool {
        option.hasPrefix("allow") && !need(line).isEmpty && line.text("setting", line.text("policy")) != "allow"
    }

    /// Turning fully autonomous on is confirmed; so is a coworker going back to your setting while that is on.
    public static func autonomyNeedsConfirmation(_ option: String, allOn: Bool) -> Bool {
        option.hasPrefix("on") || option == "inherit" && allOn
    }

    /// The confirmation an Allow of each permission needs (§4.8).
    public static let confirmation = ["personal_share":"personal","unprompted_post":"unprompted","other_project":"other_project",
                                      "web_content":"web","code_work":"computer","unprompted_code":"computer_unprompted"]

    public static let titles = ["chat_post":"Post in your chats","room_post":"Post in group chats","personal_share":"Include your personal material",
        "unprompted_post":"Post things it starts on its own","other_project":"Use material from your other projects",
        "web_content":"Act after reading web pages","code_work":"Work on your computers","unprompted_code":"Computer work it starts on its own",
        "write_files":"Change project files","save_files":"Save files without your review","decide":"Decide instead of asking you",
        "chat_read":"Read your chats","export":"Export project material"]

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

    /// The option a line's (or a listed rule's) stored setting is (a timed Allow reads as Allow today; the server's label
    /// says until when).
    public static func option(of line: Record) -> String {
        switch line.text("setting", line.text("policy")) {
        case "allow": line.text("permission") == "chat_read" ? "allow" : line.text("expiresAt").isEmpty ? "allowAlways" : "allowToday"
        case let value: value
        }
    }

    public static let autonomyOptions = [("onHour","On for 1 hour"),("onToday","On today"),("onAlways","On"),("off","Off")]

    /// The option fully autonomous is set to.
    public static func autonomyOption(of line: Record) -> String {
        switch line.text("setting") {
        case "on": line.text("expiresAt").isEmpty ? "onAlways" : "onToday"
        case let value: value
        }
    }

    /// Each limit, its range and the amounts offered on its row.
    public static let capRange = ["dailyTokens":10_000...1_000_000_000,"postsPerHour":1...10_000,"commandsPerHour":1...10_000]
    public static let capChoices = ["dailyTokens":[500_000,1_000_000,2_000_000,5_000_000,10_000_000],"postsPerHour":[5,10,20,50,100],
                                    "commandsPerHour":[5,10,20,50,100]]
    public static let capTitles = [("dailyTokens","Tokens a day"),("postsPerHour","Posts an hour"),("commandsPerHour","Commands an hour")]

    /// What a project owner limits for everyone working in the project.
    public static let ownerLimits = ["chat_post","room_post","personal_share","unprompted_post","other_project","export","web_content","write_files","decide"]

    static func ownerConfirmation(_ key: String, _ value: String) -> String? {
        key == "autonomy" && value == "everyone" ? "everyone" : key == "groupChats" && value == "post" ? "group_post" : nil
    }

    /// Choosing `value` for the owner's `key` needs the owner's confirmation.
    public static func ownerNeedsConfirmation(_ key: String, _ value: String) -> Bool { ownerConfirmation(key, value) != nil }

    /// The record of what agents did on their own: newest first, older pages from `before`.
    public static func recordQuery(coworker: [String:String]? = nil, before: Int? = nil) -> [String:String] {
        var query = ["limit":"50"]
        if let coworker, valid(coworker) { query.merge(coworker.filter { ["profileId","projectAgentOf"].contains($0.key) }) { $1 } }
        if let before, before > 0 { query["before"] = String(before) }
        return query
    }
}
