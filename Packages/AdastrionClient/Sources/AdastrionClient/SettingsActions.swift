// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Account preferences (`PATCH /api/auth/me`) and activity emails.
public enum AccountChange {
    public static func me(_ fields: [String:Any]) throws -> Change {
        guard !fields.isEmpty else { throw CoreError("Nothing to save.") }
        guard fields["currentPassword"] == nil else { throw CoreError("Change the password with its own form.") }
        return Change("/api/auth/me","PATCH",fields)
    }

    public static func password(current: String, new: String, confirm: String, signOutDevices: Bool) throws -> Change {
        guard !current.isEmpty else { throw CoreError("Enter your current password.") }
        guard new.count >= 10 else { throw CoreError("Use at least 10 characters.") }
        guard new == confirm else { throw CoreError("The new passwords do not match.") }
        return Change("/api/auth/me","PATCH",["currentPassword":current,"newPassword":new,"signOutDevices":signOutDevices])
    }

    static let emailKeys = ["enabled","questions","failures","completions","titles"]

    /// `PUT /api/notifications/email` sends every choice. Turning emails on sends an inbox confirmation and they stay off until it
    /// is confirmed, so the categories wait while a confirmation is pending or the address is unconfirmed.
    public static func email(_ prefs: Record, set key: String, to value: Bool) throws -> Change {
        guard emailKeys.contains(key), prefs.flag("available") else { throw CoreError("Activity emails are not set up on this server.") }
        if key != "enabled", prefs.flag("pending") || prefs.flag("unconfirmed") {
            throw CoreError("Confirm your email address first.")
        }
        var body: [String:Any] = [:]
        for name in emailKeys { body[name] = prefs.flag(name) }
        body[key] = value
        return Change("/api/notifications/email","PUT",body)
    }
}

/// A new or changed MCP connection: the fields only make sense together, so one Save.
public struct McpDraft: Equatable {
    public var name = "", url = "", transport = "http", auth = "oauth"
    public var token = "", clientId = "", clientSecret = "", scope = "", headers = ""
    public var allowLan = false
    public init() {}
    public init(_ c: Record) {
        name = c.text("name"); url = c.text("url"); transport = c.text("transport","http"); auth = c.text("auth","oauth")
        clientId = c.text("clientId"); scope = c.text("scope"); allowLan = c.flag("allowLan")
    }

    /// Core keeps saved credentials only for the very same address string. It compares bytes, so this does too: Swift's `==`
    /// would also equate composed and decomposed forms of the same text, which Core treats as a new address.
    public func sameAddress(_ editing: Record?) -> Bool {
        guard let editing else { return false }
        return editing.text("url").utf8.elementsEqual(url.trimmingCharacters(in:.whitespacesAndNewlines).utf8)
    }

    /// What Core keeps when an edit leaves a field blank: saved credentials stay only at the same address, and a saved
    /// secret only under the same sign-in (a token for token sign-in, a client secret for OAuth).
    public func keeps(_ editing: Record?) -> (secret: Bool, headers: Bool) {
        guard let editing, sameAddress(editing) else { return (false,false) }
        return (editing.flag("hasSecret") && editing.text("auth") == auth, editing.flag("hasHeaders"))
    }

    /// Blank secrets and headers keep the saved ones only where `keeps` says so; otherwise they are entered again or
    /// cleared on purpose (`{}` for headers, no client ID for an OAuth client secret).
    public func change(editing: Record?) throws -> Change {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines), url = url.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { throw CoreError("Enter a name up to 80 characters.") }
        guard let parts = URLComponents(string:url), ["https","http"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false else {
            throw CoreError("Enter the server's full URL, such as https://your-server.example/mcp.")
        }
        guard ["http","sse"].contains(transport), ["oauth","token","none"].contains(auth) else { throw CoreError("Choose a transport and sign-in.") }
        let kept = keeps(editing), headers = headers.trimmingCharacters(in:.whitespacesAndNewlines)
        if auth == "token", token.isEmpty, !kept.secret { throw CoreError("Enter the bearer token.") }
        if let editing, !sameAddress(editing) {
            if editing.flag("hasHeaders"), headers.isEmpty { throw CoreError("A new address does not keep the saved headers. Enter them again, or {} for none.") }
            if auth == "oauth", editing.text("auth") == "oauth", editing.flag("hasSecret"), clientSecret.isEmpty,
               !clientId.trimmingCharacters(in:.whitespaces).isEmpty {
                throw CoreError("A new address does not keep the saved client secret. Enter it again, or clear the client ID.")
            }
        }
        var body: [String:Any] = ["name":name,"url":url,"transport":transport,"auth":auth,"allowLan":allowLan,
                                  "clientId":auth == "oauth" ? clientId.trimmingCharacters(in:.whitespaces) : "",
                                  "scope":auth == "oauth" ? scope.trimmingCharacters(in:.whitespaces) : ""]
        if auth == "token", !token.isEmpty { body["token"] = token }
        if auth == "oauth", !clientSecret.isEmpty { body["clientSecret"] = clientSecret }
        if !headers.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with:Data(headers.utf8)) as? [String:Any],
                  parsed.values.allSatisfy({ $0 is String }) else { throw CoreError("Headers must be a JSON object with string values.") }
            body["headers"] = parsed
        }
        if let editing {
            guard UUID(uuidString:editing.id) != nil else { throw CoreError("Reload the connection.") }
            return Change("/api/mcps/" + editing.id,"PUT",body)
        }
        return Change("/api/mcps","POST",body)
    }
}

public enum McpAction {
    case test, signIn, disconnect, remove
    public func change(for c: Record) throws -> Change {
        guard UUID(uuidString:c.id) != nil else { throw CoreError("Reload the connection.") }
        let root = "/api/mcps/" + c.id
        switch self {
        case .test: return Change(root + "/test")
        case .signIn:
            guard c.text("auth") == "oauth" else { throw CoreError("This connection does not use OAuth sign-in.") }
            return Change(root + "/oauth")
        case .disconnect: return Change(root + "/disconnect")
        case .remove: return Change(root,"DELETE")
        }
    }

    public static func status(_ c: Record) -> String {
        switch c.text("status") {
        case "connected":
            let n = c.number("toolCount") ?? 0
            return n > 0 ? "Connected · \(n) \(n == 1 ? "tool" : "tools")" : "Connected"
        case "needs_auth": return "Sign-in needed"
        case "error": return "Connection failed"
        default: return "Not tested"
        }
    }
}

public extension CoreAPI {
    /// The OAuth provider redirected to the server's callback inside the sign-in view. That view has no session, so this
    /// session finishes it: the server checks the state against this cookie and answers with a redirect.
    func finishMcpOAuth(_ callback: URL) async throws -> Bool {
        let path = "/api/mcps/oauth/callback"
        guard origin.contains(callback), callback.path == path,
              let query = URLComponents(url:callback,resolvingAgainstBaseURL:false)?.percentEncodedQuery,
              query.split(separator:"&").contains(where: { $0.hasPrefix("state=") }) else { throw CoreError("Unexpected sign-in address.") }
        var req = try request(path)
        var parts = URLComponents(url:req.url!,resolvingAgainstBaseURL:false)!
        parts.percentEncodedQuery = query
        req.url = parts.url
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CoreError("No HTTP response.") }
        return (300..<400).contains(http.statusCode) && http.value(forHTTPHeaderField:"Location")?.contains("mcp=connected") == true
    }
}
