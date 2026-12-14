// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Administration. The server checks the administrator again on every call.
public enum AdminAction {
    case createUser(name: String, email: String, password: String, admin: Bool)
    /// Only the fields that differ from `user` are sent.
    case update(Record, name: String, email: String, admin: Bool, enabled: Bool)
    case password(Record, String), signOut(Record), deleteUser(Record)
    case stopSandbox(String), sandboxLimit(Int)
    case atlasReach(String, revision: Int)
    /// Only the limits that were edited, against the revision they were edited on: nil leaves a limit as it is.
    case codeReplies(perAccount: Int?, server: Int?, revision: Int)
    case premium(userID: String, on: Bool), verified(userID: String, on: Bool)
    case apiPolicy(enabled: Bool?, maxKeys: Int?, revision: Int)
    case ledger(enabled: Bool), ledgerTest
    /// The Server Ledger's form: address, a new key (empty keeps the saved one) and the research options.
    case ledgerSave(url: String, key: String, options: [String:Any])
    /// A Ledger project runs for this person; nil removes the route.
    case ledgerRoute(slug: String, userID: String?)
    /// One person's API limit per day: nil is the maximum, 0 turns the API off for them.
    case apiAccount(userID: String, cap: Int?, revision: Int)
    case revokeApiKeys(userID: String)
    case lookup(String)

    public func change() throws -> Change {
        func id(_ value: String) throws -> String {
            guard UUID(uuidString:value) != nil else { throw CoreError("Reload this list.") }
            return value
        }
        func checkedPassword(_ value: String) throws -> String {
            guard value.count >= 10 else { throw CoreError("Use at least 10 characters.") }
            return value
        }
        switch self {
        case let .createUser(name,email,password,admin):
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines), email = email.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, email.contains("@") else { throw CoreError("Enter a name and a valid email address.") }
            return Change("/api/admin/users","POST",["name":name,"email":email,"password":try checkedPassword(password),"isAdmin":admin])
        case let .update(user,name,email,admin,enabled):
            var body: [String:Any] = [:]
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines), email = email.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            if name != user.text("name") { guard !name.isEmpty else { throw CoreError("Enter a name.") }; body["name"] = name }
            if email != user.text("email") { guard email.contains("@") else { throw CoreError("Enter a valid email address.") }; body["email"] = email }
            if admin != user.flag("isAdmin") { body["isAdmin"] = admin }
            if enabled == user.flag("disabled") { body["disabled"] = !enabled }
            guard !body.isEmpty else { throw CoreError("Nothing to save.") }
            return Change("/api/admin/users/" + (try id(user.id)),"PATCH",body)
        case let .password(user,value): return Change("/api/admin/users/" + (try id(user.id)),"PATCH",["password":try checkedPassword(value)])
        case .signOut(let user): return Change("/api/admin/users/" + (try id(user.id)) + "/sign-out")
        case .deleteUser(let user): return Change("/api/admin/users/" + (try id(user.id)),"DELETE")
        case .stopSandbox(let chat): return Change("/api/admin/sandboxes/" + (try id(chat)) + "/stop")
        case .sandboxLimit(let n):
            guard (1...50).contains(n) else { throw CoreError("Enter 1 to 50.") }
            return Change("/api/admin/server-limits","PATCH",["agentSandboxes":n])
        case let .atlasReach(level,revision):
            guard ["off","pilot","chats","chats_and_code"].contains(level) else { throw CoreError("Choose a level.") }
            return Change("/api/admin/atlas","PATCH",["reach":level,"expectedRevision":revision])
        case let .codeReplies(perAccount,server,revision):
            var body: [String:Any] = ["expectedRevision":revision]
            if let perAccount { guard (1...100).contains(perAccount) else { throw CoreError("Enter 1 to 100 per account.") }; body["repliesPerAccount"] = perAccount }
            if let server { guard (1...1000).contains(server) else { throw CoreError("Enter 1 to 1000 for the server.") }; body["repliesServer"] = server }
            guard body.count > 1 else { throw CoreError("Nothing to save.") }
            return Change("/api/admin/code","PATCH",body)
        case let .premium(user,on): return Change("/api/admin/premium/users/" + (try id(user)),"PUT",["premium":on])
        case let .verified(user,on): return Change("/api/admin/users/" + (try id(user)) + "/verified","PATCH",["verified":on])
        case let .apiPolicy(enabled,maxKeys,revision):
            var body: [String:Any] = ["expectedRevision":revision]
            if let enabled { body["enabled"] = enabled }
            if let maxKeys { guard (0...100).contains(maxKeys) else { throw CoreError("Enter 0 to 100.") }; body["maxKeysPerAccount"] = maxKeys }
            guard body.count > 1 else { throw CoreError("Nothing to save.") }
            return Change("/api/admin/api-keys","PATCH",body)
        case .ledger(let on): return Change("/api/admin/research","PATCH",["enabled":on])
        case .ledgerTest: return Change("/api/admin/research/test")
        case let .ledgerSave(url,key,options):
            guard let origin = ResearchAction.ledgerOrigin(url) else { throw CoreError("Use the Ledger's HTTPS address, such as https://ledger.example.com.") }
            var body = try ResearchAction.options(options).change().body ?? [:]
            body["url"] = origin
            let key = key.trimmingCharacters(in:.whitespacesAndNewlines)
            if !key.isEmpty { body["apiKey"] = key }
            return Change("/api/admin/research","PATCH",body)
        case let .ledgerRoute(slug,user):
            let slug = slug.trimmingCharacters(in:.whitespaces)
            guard slug.range(of:"^[a-z0-9][a-z0-9-]{1,63}$",options:.regularExpression) != nil else { throw CoreError("Use the Ledger project slug.") }
            return Change("/api/admin/research/route","PUT",["slug":slug,"userId":try user.map(id) ?? NSNull()])
        case let .apiAccount(user,cap,revision):
            if let cap, !(0...Self.accountDailyMax).contains(cap) { throw CoreError("Enter 0 to \(Self.accountDailyMax.formatted()), or leave it empty.") }
            return Change("/api/admin/users/" + (try id(user)) + "/api-keys","PATCH",["expectedRevision":revision,"overrideDailyTokenCap":cap ?? NSNull()])
        case .revokeApiKeys(let user): return Change("/api/admin/users/" + (try id(user)) + "/api-keys/revoke-all","POST",[:])
        case .lookup(let reference):
            let value = reference.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 64 else { throw CoreError("Enter an error reference, such as AD-….") }
            return Change("/api/admin/diagnostics/lookup","POST",["reference":value])
        }
    }

    /// Tokens a day one account may use through the API, all its keys together.
    public static let accountDailyMax = 2_000_000_000

    public static let reachLevels = [("off","Off"),("pilot","Pilot"),("chats","Chats"),("chats_and_code","Chats and Code")]

    /// Whether a refused admin call means the role is gone: the account read after it (`now`, nil when it failed) says so,
    /// or, unread, Core refused with its admins-only answer. Another 403, such as a Ledger key that cannot dispatch
    /// research, is that write's error, and the admin screen stays open.
    public static func roleLost(_ error: Error, now: Record?) -> Bool {
        guard let error = error as? CoreError, error.status == 403 else { return false }
        return now.map { !$0.flag("isAdmin") } ?? (error.code == "forbidden")
    }
}
