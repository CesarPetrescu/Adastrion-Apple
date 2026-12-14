// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct DraftFile: Identifiable {
    public let id: UUID
    public let name: String
    public let data: Data
    public let image: Bool
    public var uploadedName: String?
    /// A saved file that could not be read back yet (`data` is empty). Its draft keeps it and waits.
    public let missing: Bool
    public init(name: String, data: Data, image: Bool) {
        self.init(id: UUID(), name: name, data: data, image: image)
    }
    init(id: UUID, name: String, data: Data, image: Bool, uploadedName: String? = nil, missing: Bool = false) {
        self.id = id
        self.name = name
        self.data = data
        self.image = image
        self.uploadedName = uploadedName
        self.missing = missing
    }
}

/// Draft attachments on this device, `<root>/<client>/<chat>/<file id>`, beside the text snapshot that names them.
/// The snapshot carries the owner binding (origin, user, client): only it reads them back, and a file the saved
/// snapshot no longer names (sent and confirmed, cleared, another chat's) is removed after the next save.
public struct DraftFolder {
    let root: URL
    let folder: URL
    public init?(root: URL, client: String) {
        guard UUID(uuidString: client) != nil else { return nil }
        self.root = root
        folder = root.appendingPathComponent(client, isDirectory: true)
    }

    private func url(_ chat: String, _ file: UUID) -> URL? {
        guard UUID(uuidString: chat) != nil else { return nil }
        return folder.appendingPathComponent(chat, isDirectory: true).appendingPathComponent(file.uuidString)
    }

    /// Writes the drafts' files (held ones too) that are not on disk yet. Call before saving the snapshot.
    public func write(_ drafts: [String: PromptDraft]) throws {
        let manager = FileManager.default
        for (chat, draft) in drafts where !draft.empty {
            for file in draft.files + draft.heldFiles where !file.missing {
                guard let url = url(chat, file.id), !manager.fileExists(atPath: url.path) else { continue }
                if !manager.fileExists(atPath: root.path) {
                    try manager.createDirectory(at: root, withIntermediateDirectories: true)
                    #if canImport(Darwin)
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true // like the Keychain snapshot: this device only
                    var excluded = root
                    try? excluded.setResourceValues(values)
                    #endif
                }
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                #if os(iOS)
                try file.data.write(to: url, options: [.atomic, .completeFileProtection])
                #else
                try file.data.write(to: url, options: .atomic)
                #endif
            }
        }
    }

    /// Removes every file the saved snapshot doesn't name (nil: all of them), and other sign-ins' folders.
    /// Call only after that snapshot was saved: a file it names, readable or not, is never removed.
    public func prune(keeping saved: DraftSnapshot?) {
        let manager = FileManager.default
        for other in (try? manager.contentsOfDirectory(atPath: root.path)) ?? [] where other != folder.lastPathComponent {
            try? manager.removeItem(at: root.appendingPathComponent(other))
        }
        let named = saved?.fileIDs ?? [:]
        for chat in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let dir = folder.appendingPathComponent(chat, isDirectory: true)
            let kept = named[chat] ?? []
            let names = (try? manager.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where !kept.contains(name) { try? manager.removeItem(at: dir.appendingPathComponent(name)) }
            if kept.isEmpty { try? manager.removeItem(at: dir) }
        }
    }

    public func read(_ chat: String, _ file: UUID) -> Data? { url(chat, file).flatMap { try? Data(contentsOf: $0) } }

    /// Signing out, or turning saved drafts off: every draft file of every sign-in.
    public static func clear(root: URL) { try? FileManager.default.removeItem(at: root) }
}

/// A project group composer's unsent message: its text, request key, the post it replies to and the file it
/// staged at Core. Kept with the chat drafts, under the same owner binding. Of the other member's post it keeps
/// only a reference: id, author and the first 200 characters, never the post or its files.
public struct GroupDraft: Codable, Sendable {
    public let text: String
    public let key: String
    public let replyID: String?
    private let replyAuthor: String?
    private let replyPreview: String?
    private let staged: Data?
    public init(text: String, key: String, reply: Record?, staged: Record?) {
        self.text = text
        self.key = key
        let reply = reply.flatMap { $0.id.isEmpty ? nil : $0 }
        replyID = reply?.id
        replyAuthor = reply?.text("senderName")
        replyPreview = reply.map { String($0.text("body").prefix(200)) }
        self.staged = staged.flatMap { try? JSONSerialization.data(withJSONObject: $0.fields) }
    }
    /// The reply target as the composer and `GroupAction.message` use it.
    public func replyTo(in room: String) -> Record? {
        replyID.map { Record(["id": $0, "roomId": room, "senderName": replyAuthor ?? "", "body": replyPreview ?? ""]) }
    }
    public var file: Record? { staged.flatMap { try? Record(data: $0) } }
    /// A reply target alone is no message.
    public var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && staged == nil }
    /// The same message without its reply target or its staged file: a new message, under a new key.
    public func dropping(reply dropReply: Bool = false, file dropFile: Bool = false, in room: String) -> GroupDraft {
        GroupDraft(text: text, key: UUID().uuidString, reply: dropReply ? nil : replyTo(in: room), staged: dropFile ? nil : file)
    }
    /// The reply target is gone from the refreshed room: Core shows it deleted, or the whole room is loaded without it.
    public func replyGone(in messages: [Record], complete: Bool) -> Bool {
        guard let replyID else { return false }
        guard let post = messages.first(where: { $0.id == replyID }) else { return complete }
        return !post.text("deletedAt").isEmpty
    }
}

public struct Controller {
    public let kind: String
    public let id: String
    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }
    public var fields: [String: String] { ["kind": kind, "id": id] }
    public func owns(_ holder: Record) -> Bool { holder.text("kind") == kind && holder.id == id }
    public func supports(_ device: Record?) -> Bool {
        ["ios", "macos"].contains(kind) && device?.flag("appleControl") == true
    }
}

public struct PromptDraft {
    public private(set) var key = UUID().uuidString
    public var text = ""
    public var files: [DraftFile] = []
    public private(set) var revision: Int?
    public var followUp = false
    /// The behaviour posted under `key` ("" for none) while Core has not confirmed it. Every retry,
    /// even after a relaunch, repeats it: Core refuses a reused clientId with a different payload.
    public private(set) var attempt: String?
    /// Shared or generated content that arrived while this draft was being delivered. It never joins
    /// the posted body: it becomes the next draft once Core accepts this one.
    public private(set) var heldText = ""
    public private(set) var heldFiles: [DraftFile] = []
    /// The key of a post whose answer was lost, so Core may already have it. Core refuses some retries
    /// (a missing upload, lost app control) before it looks up the key, so a refusal can't settle it:
    /// that post stays as it was and new content stays held until a send is confirmed or the composer is cleared.
    public private(set) var unresolved: String?
    /// Core holds another message under `key` (409 request_key_reused): this one changed after an earlier version may
    /// have been sent. Send stays off until the person sends it as a new message (`edit`).
    public private(set) var conflict = false
    public var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }
    /// Saved files of this draft (held ones too) that could not be read back yet. Send waits for them.
    public var unreadable: [String] { (files + heldFiles).filter(\.missing).map(\.name) }
    public var holding: Bool { !heldText.isEmpty || !heldFiles.isEmpty }
    /// New content waits apart while a post is pending, unconfirmed or unresolved.
    public func holds(pending: Bool) -> Bool { pending || attempt != nil || unresolved != nil }
    /// The files that content arriving now joins.
    public func receiving(pending: Bool) -> [DraftFile] { holds(pending: pending) ? heldFiles : files }
    public init() {}

    /// Text controls can submit the same value again when their focus or enabled state changes.
    /// Keep a stable request ID until the draft actually changes.
    public mutating func updateText(_ value: String, revision: Int?) {
        guard value != text else { return }
        edit(revision: revision) { $0.text = value }
    }

    /// A changed draft is a new message: new key, no attempt, and held content joins it unless an
    /// earlier post is unresolved. Clearing the composer ends that wait.
    public mutating func edit(revision: Int?, _ change: (inout PromptDraft) -> Void = { _ in }) {
        if empty { self.revision = revision }
        key = UUID().uuidString
        change(&self)
        attempt = nil
        conflict = false
        if empty { unresolved = nil }
        release()
    }

    /// The person kept this draft after Code session control changed: only the revision it goes under changes.
    /// Key and behaviour stay, so Core still recognises a resend of a message it may hold (control is no part of it).
    public mutating func review(revision: Int?) { self.revision = revision }

    /// Adds shared or generated content. While this draft is being delivered (`pending`, or posted
    /// and unconfirmed) it is held instead, so the posted body and its key stay as they were.
    /// Held content is only ever added to: a replacement can't erase a share that waits.
    public mutating func add(_ value: String, files: [DraftFile] = [], replace: Bool = false, pending: Bool, revision: Int?) {
        if holds(pending: pending) {
            heldText = Self.join(heldText, value)
            heldFiles += files
        } else {
            edit(revision: revision) { $0.text = replace ? value : Self.join($0.text, value); $0.files += files }
        }
    }

    /// Records the body about to be posted under `key`.
    public mutating func posting(_ body: [String: Any]) { attempt = body["behavior"] as? String ?? "" }

    /// The answer to the post under `key` was lost.
    public mutating func lost() { if attempt != nil { unresolved = key } }

    /// Core holds another message under this key.
    public mutating func reused() {
        unresolved = key
        conflict = true
    }

    /// Core refused this post. If an earlier post of the same key may have arrived, nothing changes.
    /// Otherwise Core saved nothing: the draft is open again, with held content added.
    public mutating func refused() {
        guard unresolved != key else { return }
        attempt = nil
        release()
    }

    /// Held content joins the draft once nothing is pending or unresolved.
    public mutating func release() {
        guard attempt == nil, unresolved == nil, holding else { return }
        text = Self.join(text, heldText)
        files += heldFiles
        heldText = ""
        heldFiles = []
    }

    /// Files that can be read again take their place; the rest stay missing.
    public mutating func reload(_ read: (DraftFile) -> Data?) {
        func fill(_ list: [DraftFile]) -> [DraftFile] {
            list.map { file in
                guard file.missing, let data = read(file) else { return file }
                return DraftFile(id: file.id, name: file.name, data: data, image: file.image, uploadedName: file.uploadedName)
            }
        }
        files = fill(files)
        heldFiles = fill(heldFiles)
    }

    /// Lets go of the files that could not be read. A held one leaves quietly; one in the message makes it a new message.
    public mutating func dropUnreadable(revision: Int?) {
        heldFiles.removeAll(where: \.missing)
        if files.contains(where: \.missing) { edit(revision: revision) { $0.files.removeAll(where: \.missing) } }
    }

    /// The draft after Core accepted this one: what was held meanwhile, or nil.
    public func next(revision: Int?) -> PromptDraft? {
        guard holding else { return nil }
        var draft = PromptDraft()
        draft.add(heldText, files: heldFiles, pending: false, revision: revision)
        return draft
    }

    /// A Code message's control fields: who sends it, under the revision it was reviewed for. They are no part of the
    /// message's identity, so a retry of a cached body carries the current ones.
    public func control(for chat: Record, controller: Controller, device: Record?) throws -> [String: Any] {
        guard chat.isCode else { return [:] }
        guard controller.supports(device), device?.id == chat.execution.text("deviceId"),
              device?.flag("online") == true, !chat.archived else {
            throw CoreError("This Code session is read-only.")
        }
        guard let revision, revision == chat.execution.number("controllerRevision") else {
            throw CoreError("Session control changed. Review the current controller before sending.")
        }
        let holder = chat.execution.object("controller")
        guard holder.id.isEmpty || controller.owns(holder) else { throw CoreError("Take control before sending.") }
        return ["client": controller.fields, "expectedControllerRevision": revision]
    }

    /// What one message can carry: 8 photos up to 22 MB in total and 10 documents.
    public static func limit(_ files: [DraftFile]) throws {
        let photos = files.filter(\.image)
        guard photos.count <= 8, files.count - photos.count <= 10,
              photos.reduce(0, { $0 + $1.data.count }) <= 22 * 1024 * 1024 else {
            throw CoreError("Send fewer attachments in this message.")
        }
    }

    private static func join(_ a: String, _ b: String) -> String { [a, b].filter { !$0.isEmpty }.joined(separator: "\n\n") }

    public func body(for chat: Record, controller: Controller, device: Record?, running: Bool) throws -> [String: Any] {
        guard !empty else { throw CoreError("Type a message or add a photo.") }
        guard unreadable.isEmpty else { throw CoreError("Can't read \(unreadable.joined(separator: ", ")) on this device yet.") }
        var body: [String: Any] = ["text": text, "clientId": key]
        if let attempt { if !attempt.isEmpty { body["behavior"] = attempt } }
        else if running { body["behavior"] = followUp ? "followUp" : "steer" }
        body.merge(try control(for: chat, controller: controller, device: device)) { $1 }
        try Self.limit(files)
        let photos = files.filter(\.image)
        let docs = files.filter { !$0.image }
        if !photos.isEmpty {
            body["images"] = photos.map { ["data": $0.data.base64EncodedString(), "mimeType": "image/jpeg"] }
        }
        if !docs.isEmpty {
            let names = docs.compactMap(\.uploadedName)
            guard names.count == docs.count else { throw CoreError("Some files still need uploading.") }
            body["attachments"] = names
        }
        return body
    }
}

/// A session-scoped snapshot of the drafts: text here, file bytes in a `DraftFolder` (named by id). A file that can't
/// be read back comes back `missing`: its draft keeps it (a send without it would be another message), waits, and
/// the snapshot keeps naming it, so its bytes are never pruned. A posted draft keeps its attempt, so a send after a
/// relaunch repeats the same payload.
public struct DraftSnapshot: Codable, Sendable {
    fileprivate struct SavedFile: Codable {
        let id: String
        let name: String
        let image: Bool
        let uploaded: String?
    }
    fileprivate struct Saved: Codable {
        let text: String
        let key: String
        let revision: Int?
        let followUp: Bool
        var attempt: String?
        var held: String?
        var unresolved: String?
        var conflict: Bool?
        var files: [SavedFile]?
        var heldFiles: [SavedFile]?
    }
    private let origin: String
    private let user: String
    private let client: String
    private let entries: [String:Saved]
    private let groups: [String:GroupDraft]?

    public init(origin: Origin, user: String, client: String, drafts: [String:PromptDraft], groups: [String:GroupDraft] = [:]) {
        self.origin = origin.url.absoluteString
        self.user = user
        self.client = client
        func saved(_ files: [DraftFile]) -> [SavedFile]? {
            files.isEmpty ? nil : files.map { SavedFile(id:$0.id.uuidString,name:$0.name,image:$0.image,uploaded:$0.uploadedName) }
        }
        entries = drafts.compactMapValues { draft in
            guard !draft.empty else { return nil }
            return Saved(text:draft.text,key:draft.key,revision:draft.revision,followUp:draft.followUp,
                         attempt:draft.attempt,held:draft.heldText.isEmpty ? nil : draft.heldText,
                         unresolved:draft.unresolved,conflict:draft.conflict ? true : nil,
                         files:saved(draft.files),heldFiles:saved(draft.heldFiles))
        }
        let kept = groups.filter { !$0.value.empty }
        self.groups = kept.isEmpty ? nil : kept
    }

    private func owned(origin: Origin, user: String, client: String) -> Bool {
        self.origin == origin.url.absoluteString && self.user == user && self.client == client && !user.isEmpty && !client.isEmpty
    }

    public func restore(origin: Origin, user: String, client: String, files: DraftFolder? = nil) -> [String:PromptDraft]? {
        guard owned(origin:origin, user:user, client:client) else { return nil }
        var drafts: [String:PromptDraft] = [:]
        for (chat, saved) in entries where UUID(uuidString:saved.key) != nil {
            func load(_ list: [SavedFile]?) -> [DraftFile] {
                (list ?? []).compactMap { file in
                    guard let id = UUID(uuidString:file.id) else { return nil }
                    let data = files?.read(chat, id)
                    return DraftFile(id:id, name:file.name, data:data ?? Data(), image:file.image, uploadedName:file.uploaded,
                                     missing:data == nil)
                }
            }
            drafts[chat] = PromptDraft(restoring:saved, files:load(saved.files), held:load(saved.heldFiles))
        }
        return drafts
    }

    /// Chat → the file ids this snapshot names.
    var fileIDs: [String:Set<String>] {
        entries.mapValues { Set((($0.files ?? []) + ($0.heldFiles ?? [])).map(\.id)) }
    }

    public func restoreGroups(origin: Origin, user: String, client: String) -> [String:GroupDraft] {
        owned(origin:origin, user:user, client:client) ? groups ?? [:] : [:]
    }
}

private extension PromptDraft {
    init(restoring saved: DraftSnapshot.Saved, files attached: [DraftFile], held: [DraftFile]) {
        self.init()
        files = attached
        heldFiles = held
        text = saved.text
        key = saved.key
        revision = saved.revision
        followUp = saved.followUp
        attempt = saved.attempt
        heldText = saved.held ?? ""
        // An attempt saved before its post has no known answer.
        unresolved = saved.unresolved ?? (saved.attempt == nil ? nil : saved.key)
        // A refused key stays refused after a relaunch: Send waits for Send as new.
        conflict = saved.conflict ?? false
    }
}
