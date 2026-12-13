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
    public var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }
    public var holding: Bool { !heldText.isEmpty || !heldFiles.isEmpty }
    public init() {}

    /// Text controls can submit the same value again when their focus or enabled state changes.
    /// Keep a stable request ID until the draft actually changes.
    public mutating func updateText(_ value: String, revision: Int?) {
        guard value != text else { return }
        edit(revision: revision) { $0.text = value }
    }

    /// A changed draft is a new message: new key, no attempt, and held content joins it.
    public mutating func edit(revision: Int?, _ change: (inout PromptDraft) -> Void = { _ in }) {
        if empty { self.revision = revision }
        key = UUID().uuidString
        change(&self)
        attempt = nil
        release()
    }

    public mutating func review(revision: Int?) {
        edit(revision: revision)
        self.revision = revision
    }

    /// Adds shared or generated content. While this draft is being delivered (`pending`, or posted
    /// and unconfirmed) it is held instead, so the posted body and its key stay as they were.
    public mutating func add(_ value: String, files: [DraftFile] = [], replace: Bool = false, pending: Bool, revision: Int?) {
        if pending || attempt != nil {
            heldText = replace ? value : Self.join(heldText, value)
            heldFiles += files
        } else {
            edit(revision: revision) { $0.text = replace ? value : Self.join($0.text, value); $0.files += files }
        }
    }

    /// Records the body about to be posted under `key`.
    public mutating func posting(_ body: [String: Any]) { attempt = body["behavior"] as? String ?? "" }

    /// Core refused the attempt and saved nothing: the draft is open again, with held content added.
    public mutating func refused() {
        attempt = nil
        release()
    }

    /// Held content joins the draft once nothing is pending.
    public mutating func release() {
        guard attempt == nil, holding else { return }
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

    private static func join(_ a: String, _ b: String) -> String { [a, b].filter { !$0.isEmpty }.joined(separator: "\n\n") }

    public func body(for chat: Record, controller: Controller, device: Record?, running: Bool) throws -> [String: Any] {
        guard !empty else { throw CoreError("Type a message or add a photo.") }
        var body: [String: Any] = ["text": text, "clientId": key]
        if let attempt { if !attempt.isEmpty { body["behavior"] = attempt } }
        else if running { body["behavior"] = followUp ? "followUp" : "steer" }
        if chat.isCode {
            guard controller.supports(device), device?.id == chat.execution.text("deviceId"),
                  device?.flag("online") == true, !chat.archived else {
                throw CoreError("This Code session is read-only.")
            }
            guard let revision, revision == chat.execution.number("controllerRevision") else {
                throw CoreError("Session control changed. Review the current controller before sending.")
            }
            let holder = chat.execution.object("controller")
            guard holder.id.isEmpty || controller.owns(holder) else { throw CoreError("Take control before sending.") }
            body["client"] = controller.fields
            body["expectedControllerRevision"] = revision
        }
        let photos = files.filter(\.image)
        let docs = files.filter { !$0.image }
        guard photos.count <= 8, docs.count <= 10,
              photos.reduce(0, { $0 + $1.data.count }) <= 22 * 1024 * 1024 else {
            throw CoreError("Send fewer attachments in this message.")
        }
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
                         attempt:draft.attempt,held:draft.heldText.isEmpty ? nil : draft.heldText)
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
    }
}
