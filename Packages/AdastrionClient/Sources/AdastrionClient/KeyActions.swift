// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Git SSH keys and their SSH connections. Responses carry only public halves.
public enum GitKeyAction {
    case create(name: String, projectID: String?)
    case delete, checkHost(host: String, port: String), removeConnection(Record)

    /// `key` is the key acted on (ignored by `create`).
    public func change(for key: Record = Record()) throws -> Change {
        if case let .create(name,project) = self {
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80 else { throw CoreError("Name the key (up to 80 characters).") }
            return Change("/api/git-keys","POST",["name":name,"projectId":project.flatMap { $0.isEmpty ? nil : $0 } ?? NSNull()])
        }
        guard UUID(uuidString:key.id) != nil else { throw CoreError("Reload the keys.") }
        let root = "/api/git-keys/" + key.id
        switch self {
        case .delete:
            guard key.flag("canManage") else { throw CoreError("Only the project owner can delete this key.") }
            return Change(root,"DELETE")
        case let .checkHost(host,port):
            guard let number = Int(port), (1...65535).contains(number), !host.trimmingCharacters(in:.whitespaces).isEmpty else {
                throw CoreError("Enter a host and a port from 1 to 65535.")
            }
            return Change(root + "/check-host","POST",["host":host.trimmingCharacters(in:.whitespaces),"port":number])
        case let .removeConnection(c):
            guard UUID(uuidString:c.id) != nil else { throw CoreError("Reload the keys.") }
            return Change(root + "/connections/" + c.id,"DELETE")
        case .create: throw CoreError("Invalid key action.")
        }
    }

    /// One `type key` line per host key, as the form and the server's `hostKeys` text take them.
    public static func hostKeysText(_ keys: [Record]) -> String {
        keys.map { $0.text("type") + " " + $0.text("key") }.joined(separator:"\n")
    }
}

/// An SSH connection as typed. A connection without host keys can trust the first key it sees.
public struct SshDraft: Equatable {
    public var alias = "", host = "", port = "22", user = "git", jumpID = "", hostKeys = "", note = ""
    public var trustFirst = false
    public init() {}
    public init(_ c: Record) {
        alias = c.text("alias"); host = c.text("host"); port = String(c.number("port") ?? 22); user = c.text("user")
        jumpID = c.text("jumpId"); hostKeys = GitKeyAction.hostKeysText(c.records("hostKeys")); note = c.text("note")
        trustFirst = c.flag("trustFirst")
    }

    public func change(key: Record, editing: Record?) throws -> Change {
        guard UUID(uuidString:key.id) != nil else { throw CoreError("Reload the keys.") }
        let alias = alias.trimmingCharacters(in:.whitespaces).lowercased(), host = host.trimmingCharacters(in:.whitespaces)
        let user = user.trimmingCharacters(in:.whitespaces), keys = hostKeys.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !alias.isEmpty, !host.isEmpty, !user.isEmpty else { throw CoreError("An SSH connection needs an alias, a host and a user.") }
        guard let number = Int(port.trimmingCharacters(in:.whitespaces)), (1...65535).contains(number) else { throw CoreError("Enter a port from 1 to 65535.") }
        var body: [String:Any] = ["alias":alias,"host":host,"port":number,"user":user,"jumpId":jumpID.isEmpty ? NSNull() : jumpID,
                                  "hostKeys":keys,"trustFirst":keys.isEmpty && trustFirst,"note":note.trimmingCharacters(in:.whitespacesAndNewlines)]
        let root = "/api/git-keys/" + key.id + "/connections"
        guard let editing else { return Change(root,"POST",body) }
        guard UUID(uuidString:editing.id) != nil, let revision = editing.number("revision") else { throw CoreError("Reload the connection.") }
        body["expectedRevision"] = revision
        return Change(root + "/" + editing.id,"PATCH",body)
    }
}

/// Personal API keys. Create and rotate answer the secret once: it is shown, never stored or retried.
public enum ApiKeyAction {
    case create(name: String, dailyTokenCap: Int?, models: [String]?, expiryDays: Int?)
    case rename(String), rotate, revoke
    /// The key's own daily token limit, within the account's.
    case limit(Int)

    public func change(for key: Record = Record()) throws -> Change {
        if case let .create(name,cap,models,expiry) = self {
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80 else { throw CoreError("Name the key (up to 80 characters).") }
            var body: [String:Any] = ["name":name]
            if let cap { guard cap > 0 else { throw CoreError("Enter a daily token limit above zero.") }; body["dailyTokenCap"] = cap }
            if let models { body["allowedModelIds"] = models }
            if let expiry { guard [30,90,365].contains(expiry) else { throw CoreError("Choose 30, 90 or 365 days.") }; body["expiryDays"] = expiry }
            return Change("/api/me/api-keys","POST",body)
        }
        guard UUID(uuidString:key.id) != nil, let revision = key.number("revision") else { throw CoreError("Reload the keys.") }
        let root = "/api/me/api-keys/" + key.id
        switch self {
        case .rename(let name):
            let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80 else { throw CoreError("Name the key (up to 80 characters).") }
            return Change(root,"PATCH",["expectedRevision":revision,"name":name])
        case .limit(let cap):
            guard (1...Self.keyDailyMax).contains(cap) else { throw CoreError("Enter 1 to \(Self.keyDailyMax.formatted()) tokens a day.") }
            return Change(root,"PATCH",["expectedRevision":revision,"dailyTokenCap":cap])
        case .rotate: return Change(root + "/rotate","POST",["expectedRevision":revision])
        case .revoke: return Change(root,"DELETE")
        case .create: throw CoreError("Invalid key action.")
        }
    }

    public static let keyDailyMax = 1_000_000_000

    /// A create or rotate that failed without the server refusing it (no answer, a server error, an answer that cannot be
    /// read) may have gone through, and its secret is then lost: the owner checks the keys and replaces that one.
    public static func uncertain(_ error: Error) -> Bool {
        guard let error = error as? CoreError else { return true }
        return !(400..<500).contains(error.status)
    }

    /// The secret from a create or rotate answer, only when it belongs to the key it came with.
    public static func secret(from reply: Record) throws -> (key: Record, secret: String) {
        let key = reply.object("key"), secret = reply.text("secret")
        guard UUID(uuidString:key.id) != nil, secret.hasPrefix("adk_"), secret.count == 44,
              secret.dropFirst(4).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              secret.hasPrefix(key.text("prefix","adk_")) else { throw CoreError("The new key could not be verified. Revoke it and try again.") }
        return (key, secret)
    }
}
