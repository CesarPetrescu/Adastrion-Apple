// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct AtlasOffer: Identifiable {
    public let level: String
    public var id:String { level }
    public let revision:Int
    public let warnings:[String]
    public let name:String
    public var label:String { "Always allow in " + name }
    public var detail:String {
        var words = ["This also lets Atlas act here in the future without asking each time."]
        if warnings.contains("personal") { words.append("It can share your personal material here.") }
        if warnings.contains("unprompted") { words.append("It can start new posts on its own.") }
        if level == "session" || level == "device" { words.append("Commands run with your computer account's permissions.") }
        if level == "device" { words.append("This changes access for the entire computer, even if sending this particular post fails.") }
        return words.joined(separator:" ")
    }
    public static func choices(_ post:Record) -> [Self] {
        guard ReachAnswer.offered(post).contains(.allowOnce) else { return [] }
        let code = post.text("capability") == "code_work"
        var seen = Set<String>()
        return post.records("canRemember").compactMap { offer in
            let level = offer.text("level"), warnings = offer.strings("confirm")
            guard offer.text("policy") == "allow", (code ? ["session","device"] : ["chat","room","project"]).contains(level),
                  let revision = offer.number("revision"), revision >= 0,
                  warnings.allSatisfy({ ["personal","unprompted"].contains($0) }),
                  offer.fields["confirm"] == nil || offer.fields["confirm"] is [String], seen.insert(level).inserted else { return nil }
            let name:String
            switch level {
            case "project": name = "project “" + post.object("target").text("projectName","this project") + "”"
            case "device": name = "computer “" + post.object("code").text("deviceName","this computer") + "”"
            default: name = (level == "room" ? "group chat" : level) + " “" + ReachAnswer.place(post) + "”"
            }
            return Self(level:level,revision:revision,warnings:warnings,name:name)
        }
    }

    public func changes(post:Record,key:String) throws -> [Change] {
        guard Self.choices(post).contains(where: { $0.level == level && $0.revision == revision && $0.warnings == warnings && $0.name == name }) else {
            throw CoreError("The permission changed. Review it again.")
        }
        let allow = try ReachAnswer.allowOnce.change(post,key:key)
        if level == "device" {
            return [try AtlasPolicy.write(device:true,id:post.object("code").text("deviceId"),policy:"allow",revision:revision),allow]
        }
        var body = allow.body ?? [:]
        body["remember"] = ["level":level,"policy":"allow","confirmed":warnings,"expectedRevision":revision] as [String:Any]
        return [Change(allow.path,allow.method,body)]
    }
}

public enum AtlasPolicy {
    public static func write(device:Bool = false,id:String,policy:String,revision:Int) throws -> Change {
        guard UUID(uuidString:id) != nil, revision >= 0, ["inherit","ask","allow","deny"].contains(policy) else { throw CoreError("Reload the permission first.") }
        let scope = device ? ["level":"device","deviceId":id] : ["level":"session","chatId":id]
        return Change("/api/reach/policy","PUT",["capability":"code_work","scope":scope,"policy":policy,"expectedRevision":revision])
    }
    public static func explain(_ capability:String,id:String,device:Bool) throws -> Change {
        guard UUID(uuidString:id) != nil, ["chat_read","chat_post","code_work"].contains(capability),
              !device || capability == "code_work" else { throw CoreError("Choose an available place.") }
        return Change("/api/reach/explain","GET",query:["capability":capability,device ? "deviceId" : "chatId":id])
    }
}
