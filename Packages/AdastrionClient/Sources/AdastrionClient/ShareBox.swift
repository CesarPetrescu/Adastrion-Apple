// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One sign-in: the server, the account and the client ID made at that sign-in, so it is new every time.
/// Shares, the share sheet's chat list, background alert records and alert taps each belong to one, and
/// nothing of one reaches another account or a later sign-in.
public struct SignIn: Codable, Hashable, Sendable {
    public let origin: String
    public let account: String
    public let client: String
    public init(origin: String, account: String, client: String) {
        self.origin = origin
        self.account = account
        self.client = client
    }
    /// For UserDefaults and notification payloads.
    public var key: String { [origin, account, client].joined(separator: "\n") }
    /// A saved `key`; nil for build 7's, which named no client.
    public init?(key: String) {
        let parts = key.components(separatedBy: "\n")
        guard parts.count == 3 else { return nil }
        self.init(origin: parts[0], account: parts[1], client: parts[2])
    }

    /// Whose a file opened in the app is: the signed-in account's; while signed out, the saved sign-in's only while
    /// its credentials are still kept (being restored at launch). Otherwise nobody's, until an owner assigns it.
    public static func opener(signedIn: SignIn?, saved key: String?, keptClient: String?) -> SignIn? {
        if let signedIn { return signedIn }
        guard let saved = key.flatMap(SignIn.init(key:)), keptClient == saved.client else { return nil }
        return saved
    }

    /// A saved `key` of another sign-in of this account, or build 7's "<origin> <account>".
    public func sameAccount(_ saved: String) -> Bool {
        saved == origin + " " + account || saved.hasPrefix(origin + "\n" + account + "\n")
    }
}

/// Something another app shared with Adastrion, waiting to become a composer draft. Nothing is sent.
/// A failed import keeps it: what was placed leaves it (`text` empties, `files` shrink) and a chat it
/// created becomes its `chat`, so a retry neither repeats text nor makes another chat.
public struct SharedDrop: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var created = Date()
    /// Shared text and links, one per line.
    public var text: String
    /// Paths inside the drop's folder, `<n>/<name>`.
    public var files: [String]
    /// An existing chat, or nil for a new chat (in `project` when set).
    public var chat: String?
    public var chatOnly: Bool?
    public var project: String?
    /// The sign-in the share sheet offered its chats for. Nil for a file opened before anyone signed in:
    /// that one only ever becomes a new chat.
    public var owner: SignIn?
    /// True for a file opened while signed out, which waits for whoever signs in next. A drop with neither this nor
    /// an owner is build 7's: it belongs to build 7's saved account and goes when another account signs in.
    public var unowned: Bool?
    public init(text: String = "", files: [String] = [], chat: String? = nil, project: String? = nil, owner: SignIn? = nil) {
        self.text = text
        self.files = files
        self.chat = chat
        self.project = project
        self.owner = owner
    }

    public enum Claim: Equatable { case mine, ask, gone }

    /// What this drop is to the signed-in `owner`: its own, also from an earlier sign-in of the same account
    /// that expired; nobody's (a file opened before sign-in, or a build 7 share that survived because no other
    /// account has signed in since), which waits for the owner to assign it and never imports by itself; or
    /// another account's, which goes.
    public func claim(by owner: SignIn) -> Claim {
        guard let mine = self.owner else { return .ask }
        return mine.origin == owner.origin && mine.account == owner.account ? .mine : .gone
    }
}

/// A recent chat, or a project for a new chat, that the share sheet offers. The app writes these.
public struct ShareTarget: Codable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let project: Bool
    public init(id: String, title: String, project: Bool) {
        self.id = id
        self.title = title
        self.project = project
    }
}

/// The signed-in account's recent chats and projects. Without it the share sheet takes nothing.
public struct ShareTargets: Codable, Equatable {
    public let owner: SignIn
    public let targets: [ShareTarget]
}

/// One folder per drop under `root`. A drop counts once its `drop.json` exists, so a cancelled or
/// interrupted share never imports half its files.
public struct ShareBox: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    /// App Groups to try, first match wins: those a signer names in Info.plist (`ALTAppGroups`, set by
    /// AltStore and SideStore), then `group.<main app bundle ID>`, which iloader registers for the
    /// bundle ID it rewrites while signing. The share extension's ID is the app's plus `.share`.
    public static func groups(bundleID: String, info: [String: Any]) -> [String] {
        let main = bundleID.hasSuffix(".share") ? String(bundleID.dropLast(6)) : bundleID
        let ids = (info["ALTAppGroups"] as? [String] ?? []) + ["group." + main]
        return ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The App Group's box: the first group this process was given whose folder it can write. Nil when the signer
    /// gave it none (iloader can sign the share extension without one): the caller says so, or uses `local`.
    public static func group(bundleID: String, info: [String: Any], container: (String) -> URL?) -> ShareBox? {
        for id in groups(bundleID: bundleID, info: info) {
            guard let url = container(id) else { continue }
            let box = ShareBox(root: url.appendingPathComponent("Shared", isDirectory: true))
            if (try? FileManager.default.createDirectory(at: box.root, withIntermediateDirectories: true)) != nil { return box }
        }
        return nil
    }

    /// Without an App Group (the Mac, which runs outside the sandbox, or a signer that gave none): a folder
    /// of this app's own under Application Support, never a name another program could share.
    public static func local(support: URL, bundleID: String) -> ShareBox {
        let app = bundleID.isEmpty ? "com.adastrion.code" : bundleID
        return ShareBox(root: support.appendingPathComponent(app, isDirectory: true).appendingPathComponent("Shares", isDirectory: true))
    }

    /// iOS hands a file opened in the app over as a copy in the app's own Documents/Inbox. Only that copy may go.
    public static func inboxCopy(_ file: URL, documents: URL) -> Bool {
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        return file.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == inbox
    }

    private func folder(_ drop: SharedDrop) -> URL { root.appendingPathComponent(drop.id.uuidString, isDirectory: true) }

    /// Where the drop's next file goes: `<n>/<name>` with only the last path component of `name`.
    public func slot(for drop: SharedDrop, named name: String) throws -> (path: String, url: URL) {
        var clean = URL(fileURLWithPath: name).lastPathComponent
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty || clean == "/" { clean = "Shared file" }
        let path = "\(drop.files.count)/\(clean)"
        let url = folder(drop).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (path, url)
    }

    public func add(_ data: Data, named name: String, to drop: inout SharedDrop) throws {
        let slot = try slot(for: drop, named: name)
        try data.write(to: slot.url)
        drop.files.append(slot.path)
    }

    public func add(_ file: URL, named name: String, to drop: inout SharedDrop) throws {
        let slot = try slot(for: drop, named: name)
        try FileManager.default.copyItem(at: file, to: slot.url)
        drop.files.append(slot.path)
    }

    /// Marks the drop complete, or records what an import already placed; the app imports it on its next activation.
    public func finish(_ drop: SharedDrop) throws {
        try FileManager.default.createDirectory(at: folder(drop), withIntermediateDirectories: true)
        try JSONEncoder().encode(drop).write(to: folder(drop).appendingPathComponent("drop.json"), options: .atomic)
    }

    /// Complete drops, oldest first.
    public func pending() -> [SharedDrop] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { name -> SharedDrop? in
            let file = root.appendingPathComponent(name).appendingPathComponent("drop.json")
            guard let data = try? Data(contentsOf: file), let drop = try? JSONDecoder().decode(SharedDrop.self, from: data),
                  drop.id.uuidString == name else { return nil }
            return drop
        }.sorted { $0.created < $1.created }
    }

    /// A file of a complete drop; nil for a path that leaves its folder.
    public func url(_ path: String, in drop: SharedDrop) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Int(parts[0]) != nil, !parts[1].isEmpty, !parts[1].hasPrefix(".") else { return nil }
        return folder(drop).appendingPathComponent(path)
    }

    /// A folder this box made: a drop ID holding only `drop.json` and numbered folders of one file each.
    func made(_ name: String) -> Bool {
        let fm = FileManager.default
        let folder = root.appendingPathComponent(name, isDirectory: true)
        guard UUID(uuidString: name)?.uuidString == name, let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        return entries.allSatisfy { entry in
            if entry == "drop.json" { return true }
            guard !entry.isEmpty, entry.allSatisfy(\.isASCII), entry.allSatisfy(\.isNumber),
                  let inner = try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(entry).path) else { return false }
            return inner.count <= 1
        }
    }

    public func remove(_ drop: SharedDrop) {
        if made(drop.id.uuidString) { try? FileManager.default.removeItem(at: folder(drop)) }
    }

    /// Sign-out: an account's drops, build 7's among them, and the recent chat list go. Only what this box made,
    /// never the root or anything else in it. Files opened signed out (`unowned`) stay, finished or still being
    /// copied (`copying`), for the next owner.
    public func removeAll(copying: Set<UUID> = []) {
        let fm = FileManager.default
        let kept = Set((pending().filter { $0.owner == nil && $0.unowned == true }.map(\.id) + copying).map(\.uuidString))
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !kept.contains(name) {
            if name == "targets.json" || made(name) { try? fm.removeItem(at: root.appendingPathComponent(name)) }
            // a drop folder holding something this box did not make (a stray .DS_Store): keep the folder, drop its
            // manifest, so `pending()` never lists it and no other account is offered it
            else if UUID(uuidString: name)?.uuidString == name { try? fm.removeItem(at: root.appendingPathComponent(name).appendingPathComponent("drop.json")) }
        }
    }

    /// The share sheet takes nothing until an account is signed in again.
    public func removeTargets() { try? FileManager.default.removeItem(at: root.appendingPathComponent("targets.json")) }

    public var targets: ShareTargets? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("targets.json")) else { return nil }
        return try? JSONDecoder().decode(ShareTargets.self, from: data)
    }

    public func save(targets: [ShareTarget], owner: SignIn) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(ShareTargets(owner: owner, targets: targets)).write(to: root.appendingPathComponent("targets.json"), options: .atomic)
    }
}
