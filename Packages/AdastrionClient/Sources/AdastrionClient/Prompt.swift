// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct DraftFile: Identifiable {
    public let id = UUID()
    public let name: String
    public let data: Data
    public let image: Bool
    public var uploadedName: String?
    public init(name: String, data: Data, image: Bool) {
        self.name = name
        self.data = data
        self.image = image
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
            guard !chat.isCode else { throw CoreError("Code messages only support images.") }
            let names = docs.compactMap(\.uploadedName)
            guard names.count == docs.count else { throw CoreError("Some files still need uploading.") }
            body["attachments"] = names
        }
        return body
    }
}

/// A session-scoped text snapshot. An attachment draft is excluded as a whole,
/// since retrying the same request without its files would change the message.
/// A posted draft keeps its attempt, so a send after a relaunch repeats the same payload.
public struct DraftSnapshot: Codable, Sendable {
    fileprivate struct Saved: Codable {
        let text: String
        let key: String
        let revision: Int?
        let followUp: Bool
        var attempt: String?
        var held: String?
        var unresolved: String?
        var conflict: Bool?
    }
    private let origin: String
    private let user: String
    private let client: String
    private let entries: [String:Saved]

    public init(origin: Origin, user: String, client: String, drafts: [String:PromptDraft]) {
        self.origin = origin.url.absoluteString
        self.user = user
        self.client = client
        entries = drafts.compactMapValues { draft in
            guard !draft.empty, draft.files.isEmpty else { return nil }
            return Saved(text:draft.text,key:draft.key,revision:draft.revision,followUp:draft.followUp,
                         attempt:draft.attempt,held:draft.heldText.isEmpty ? nil : draft.heldText,
                         unresolved:draft.unresolved,conflict:draft.conflict ? true : nil)
        }
    }

    public func restore(origin: Origin, user: String, client: String) -> [String:PromptDraft]? {
        guard self.origin == origin.url.absoluteString, self.user == user, self.client == client,
              !user.isEmpty, !client.isEmpty else { return nil }
        return entries.compactMapValues { saved in
            guard UUID(uuidString:saved.key) != nil else { return nil }
            return PromptDraft(restoring:saved)
        }
    }
}

private extension PromptDraft {
    init(restoring saved: DraftSnapshot.Saved) {
        self.init()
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
