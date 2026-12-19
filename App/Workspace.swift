// SPDX-License-Identifier: GPL-3.0-only
// The package's AppWorkspaceTests compile this file on Linux: keep it to Foundation and AdastrionClient.
import AdastrionClient
import Foundation
import Observation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor @Observable
final class Workspace {
    let api: CoreAPI
    var account: Record
    let controller: Controller
    var onExpiry: () -> Void = {}
    /// False once this sign-in has ended (`Account.generation` moved on). Checked right before every upload and prompt POST.
    var signedIn: () -> Bool = { true }
    var chats: [Record] = []
    var projects: [Record] = []
    var models: [Record] = []
    var defaults = Record()
    var codeModels: [Record] = []
    var devices: [Record] = []
    var folders: [Record] = []
    var codeEnabled = false
    var admissionOpen = false
    var selected: String? {
        didSet {
            if selected != oldValue {
                generation = UUID()
                historyTask?.cancel()
                historyLoading = false
                historyFailed = false
                timeline = Transcript()
                status = ""
            }
        }
    }
    var watchedDevice: String?
    var filter = "All"
    var query = ""
    var hits = Set<String>()
    var connected = false
    var link = Link()
    private(set) var outbox = Outbox()
    var liveAlerts = false
    var notice: ChatNotice?
    var noticeChat: String?
    var noticeID = UUID()
    private var alertKey: String { "alerts." + api.origin.url.absoluteString + "." + account.id }
    func configureAlerts(_ enabled: Bool) {
        liveAlerts = enabled
        UserDefaults.standard.set(enabled,forKey:alertKey)
        if !enabled { notice = nil; noticeChat = nil }
    }
    var error: String?
    var loading = true
    var status = ""
    var timeline = Transcript()
    var drafts: [String: PromptDraft] = [:] { didSet { scheduleDraftSave() } }
    /// Project group composers' unsent messages, by group id (GroupConversation keeps its own copy while open).
    var groupDrafts: [String: GroupDraft] = [:] { didSet { scheduleDraftSave() } }
    private var draftDirty = false
    /// The last save failed: the saved snapshot and its files stay as they were, and the change is tried again.
    private var draftRetrying = false
    private var draftSave: Task<Void,Never>?
    private(set) var keepsTextDrafts = false
    /// The snapshot (text, keys, file names) goes to Keychain; the files it names to `draftFiles`.
    var storeDrafts: ((DraftSnapshot?) -> Bool)?
    var draftFiles: DraftFolder?

    private func scheduleDraftSave(after delay: Duration = .milliseconds(350)) {
        guard keepsTextDrafts else { return }
        draftDirty = true
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            do { try await Task.sleep(for:delay) } catch { return }
            self?.flushDrafts()
        }
    }

    func restoreDrafts(_ snapshot: DraftSnapshot) {
        guard let saved = snapshot.restore(origin:api.origin,user:account.id,client:controller.id,files:draftFiles) else { return }
        drafts = saved
        groupDrafts = snapshot.restoreGroups(origin:api.origin,user:account.id,client:controller.id)
        keepsTextDrafts = true
    }

    func keepDrafts(_ enabled: Bool) {
        draftSave?.cancel()
        keepsTextDrafts = enabled
        draftDirty = enabled
        if enabled { flushDrafts(); return }
        draftFiles?.prune(keeping:nil)
        if storeDrafts?(nil) == false { error = "Keychain could not remove the saved drafts." }
    }

    /// Files first, then the snapshot naming them, then the files that snapshot no longer names: a snapshot never
    /// names a file that was not written. A failed write or Keychain save changes nothing saved: the last good
    /// snapshot and every file it names stay, and this change stays dirty and is tried again.
    func flushDrafts() {
        draftSave?.cancel()
        guard draftDirty, keepsTextDrafts, let storeDrafts else { return }
        let snapshot = DraftSnapshot(origin:api.origin,user:account.id,client:controller.id,drafts:drafts,groups:groupDrafts)
        // ponytail: written on the main actor, once per new file (8 photos, 22 MB at most per draft)
        var saved = true
        do { try draftFiles?.write(drafts) } catch { saved = false }
        guard saved && storeDrafts(snapshot) else {
            if !draftRetrying { error = "A draft could not be saved on this device yet. It stays here and is saved again shortly." }
            draftRetrying = true
            scheduleDraftSave(after:.seconds(15))
            return
        }
        draftDirty = false
        draftRetrying = false
        draftFiles?.prune(keeping:snapshot)
    }

    /// Saved files that could not be read at restore (a locked device, a slow disk) are read again.
    func reloadDraftFiles() {
        guard let draftFiles else { return }
        for (id, draft) in drafts where !draft.unreadable.isEmpty {
            drafts[id]?.reload { draftFiles.read(id, $0.id) }
        }
    }

    /// The person lets go of the files that can't be read, so the rest of the draft can be sent.
    func removeUnreadable(_ chat: Record) {
        drafts[chat.id]?.dropUnreadable(revision: chat.execution.number("controllerRevision"))
    }

    /// Posts a project group message and settles its saved draft here, by room and request key, whether or not its
    /// view is still open. When Core no longer has the staged file (its 24-hour sweep), the draft keeps its text and
    /// loses the file; when Core refuses the reply target (403, 404), the draft loses that.
    func sendGroup(_ room: Record, text: String, reply: Record?, file: Record?, key: String) async throws {
        let id = room.id
        uncertainGroupSends.insert(key)
        do {
            let result = try await GroupAction.message(text, reply: reply, file: file, key: key)
                .change(for: room, account: account.id).send(using: api)
            guard result.object("message").text("roomId") == id else { throw CoreError("Send was not confirmed.") }
            uncertainGroupSends.remove(key)
            if groupDrafts[id]?.key == key { groupDrafts[id] = nil }
            flushDrafts()
        } catch let failure as CoreError {
            // Core answered (4xx): this key was not taken, so the draft may change under a new one
            if (400..<500).contains(failure.status) { uncertainGroupSends.remove(key) }
            let saved = groupDrafts[id].flatMap { $0.key == key ? $0 : nil }
            if file != nil, failure.status == 400, failure.message.hasPrefix("Upload the files") {
                if let saved { groupDrafts[id] = saved.dropping(file: true, in: id) }
                throw CoreError("The attached file expired. Attach it again.")
            }
            if reply != nil, [403, 404].contains(failure.status), let saved { groupDrafts[id] = saved.dropping(reply: true, in: id) }
            throw failure
        }
    }

    /// Stages a file for a project group message. It joins that group's saved draft even if the view has closed,
    /// unless the draft changed meanwhile (another key). Returns the draft it joined.
    func stageGroupFile(_ file: DraftFile, in room: String, draftKey: String) async throws -> GroupDraft? {
        // reserve the key, so a draft sent or replaced while this uploads (nil, or another key) does not take the file
        if groupDrafts[room] == nil { groupDrafts[room] = GroupDraft(text: "", key: draftKey, reply: nil, staged: nil) }
        let staged = try await api.stage(file, in: room)
        let saved = groupDrafts[room]
        guard saved?.key == draftKey else { return nil }
        let draft = GroupDraft(text: saved?.text ?? "", key: UUID().uuidString, reply: saved?.replyTo(in: room), staged: staged)
        groupDrafts[room] = draft
        return draft
    }

    /// After a room refresh: a saved reply target the room shows deleted, or that a whole-room load lacks, is dropped,
    /// and so is any once the room refused this person (`lost`: 403, 404). Returns the changed draft.
    /// Group sends with no answer from Core yet: their draft keeps its key (and reply target) until one comes,
    /// so a retry replays the same message instead of posting a second copy.
    private var uncertainGroupSends = Set<String>()

    @discardableResult
    func settleGroupReply(_ room: String, messages: [Record], complete: Bool, lost: Bool = false) -> GroupDraft? {
        // ponytail: in memory only; after a relaunch an unanswered send can still lose its reply target under a new key
        guard let draft = groupDrafts[room], draft.replyID != nil, !uncertainGroupSends.contains(draft.key),
              lost || draft.replyGone(in: messages, complete: complete) else { return nil }
        groupDrafts[room] = draft.dropping(reply: true, in: room)
        return groupDrafts[room]
    }
    var sending = Set<String>()
    var busy = false
    var historyLoading = false
    /// The last full load of the open chat failed (offline, server error): the view says so instead of "Start the conversation".
    var historyFailed = false
    private var generation = UUID()
    private var reloadID = UUID()
    private var historyID = UUID()
    private var frameCount = 0
    private var historyTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var retries: [String: Task<Void, Never>] = [:]
    /// Chat → key of an unconfirmed send whose retry found its computer away. It goes out once, when that session can
    /// take it again; other failures keep their backoff.
    private var waiting: [String: String] = [:]
    /// The latest membership check of each chat a list read left out. A newer list or record supersedes it.
    private var checks: [String: UUID] = [:]
    /// The chat whose Files and transfers sheet, or Workspace and tools sheet, is open. Both can hold a text editor:
    /// shares and alerts wait to navigate until they close.
    var transfersOpen: String?
    var toolsOpen: String?

    init(api: CoreAPI, account: Record, controller: Controller) {
        self.api = api
        self.account = account
        self.controller = controller
        liveAlerts = UserDefaults.standard.bool(forKey:alertKey)
    }

    var current: Record? { chats.first { $0.id == selected } }
    func device(_ chat: Record) -> Record? { devices.first { $0.id == chat.execution.text("deviceId") } }
    func folder(_ chat: Record) -> Record? { folders.first { $0.id == chat.execution.text("workspaceId") } }
    func canControl(_ chat: Record) -> Bool {
        guard chat.isCode else { return true }
        return codeEnabled && controller.supports(device(chat)) && device(chat)?.flag("online") == true
            && folder(chat)?.flag("appControl") == true && !chat.archived
            && chat.execution.text("connection") == "online" && chat.execution.number("controllerRevision") != nil
    }

    func report(_ failure: Error) {
        if Task.isCancelled || failure is CancellationError || (failure as? URLError)?.code == .cancelled { return }
        if (failure as? CoreError)?.status == 401 { onExpiry(); return }
        error = failure.localizedDescription
    }

    func detachDrafts() {
        draftSave?.cancel()
        keepsTextDrafts = false
        storeDrafts = nil
        draftFiles = nil
    }

    /// Ends this sign-in at once: no retry, pending send or loaded chat outlives it.
    /// The API stays open for the sign-out request; `close()` ends that too.
    func retire() {
        detachDrafts()
        generation = UUID()
        reloadID = UUID()
        checks.removeAll()
        historyTask?.cancel()
        indexTask?.cancel()
        retries.values.forEach { $0.cancel() }
        retries.removeAll()
        waiting.removeAll()
        outbox = Outbox()
        connected = false
        drafts.removeAll()
        groupDrafts.removeAll()
        chats.removeAll()
        timeline = Transcript()
    }

    func close() {
        retire()
        api.close()
    }

    #if DEBUG
    private var sample = false
    static func testWorkspace() throws -> Workspace {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TestServer.self]
        let session = Workspace(api:CoreAPI(origin:try Origin("https://example.invalid"),configuration:config),
                                account:Record(["id":"sample"]),controller:Controller(kind:"ios",id:"tester"))
        session.sample = true
        session.loading = false
        session.codeEnabled = true
        session.projects = [Record(["id":"hiking","name":"Trail Notes"])]
        session.devices = [Record(["id":"pc","name":"Studio PC","online":true,"appleControl":true])]
        session.folders = [Record(["id":"repo","name":"Trails","deviceId":"pc","appControl":true])]
        session.chats = [
            Record(["id":"sample","title":"Review paths","model":"Example","status":"idle",
                    "execution":["kind":"device","deviceId":"pc","workspaceId":"repo",
                                 "connection":"online","controllerRevision":3]]),
            Record(["id":"personal","title":"Plan a hike","projectId":"hiking","status":"idle"])
        ]
        return session
    }
    #endif

    func refresh() async {
        #if DEBUG
        if sample { return }
        #endif
        reloadDraftFiles()
        let request = UUID()
        reloadID = request
        defer { if reloadID == request { loading = false } }
        do {
            async let list = api.call("/api/chats", query: ["include":"device"])
            async let groups = api.call("/api/projects")
            async let options = api.call("/api/models")
            let (rows, projects, models) = try await (list, groups, options)
            guard request == reloadID, !Task.isCancelled else { return }
            self.projects = projects.records("projects")
            self.models = models.records("models")
            defaults = models.object("defaults")
            let known = Dictionary(chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let listed = rows.records("chats").filter { !$0.id.isEmpty }.map { chat in
                guard chat.execution.number("controllerRevision") != nil else { return chat }
                return CodeSession.newer(known[chat.id], chat) ?? chat
            }
            // A list read can predate a chat opened meanwhile: only Core's answer for that chat removes it and its draft.
            let unlisted = chats.filter { chat in (chat.id == selected || drafts[chat.id] != nil) && !listed.contains { $0.id == chat.id } }
            chats = listed + unlisted
            checks.removeAll()
            for chat in unlisted {
                let check = UUID()
                checks[chat.id] = check
                Task { await confirm(chat.id, check) }
            }
            let gate = try await api.call("/api/code/status")
            guard request == reloadID else { return }
            codeEnabled = gate.flag("enabled")
            admissionOpen = gate.flag("admissionOpen")
            if codeEnabled {
                async let d = api.call("/api/code/devices")
                async let w = api.call("/api/code/workspaces")
                async let m = api.call("/api/code/models")
                let (computers, directories, choices) = try await (d,w,m)
                guard request == reloadID, !Task.isCancelled else { return }
                devices = computers.records("devices")
                folders = directories.records("workspaces")
                codeModels = choices.records("models")
                resumeCode()
            } else {
                devices = []; folders = []; codeModels = []
            }
        } catch {
            if request == reloadID {
                admissionOpen = false
                devices = []; folders = []
                report(error)
            }
        }
    }

    /// Drops a chat and its draft only once Core says it is gone or no longer shared, and only while
    /// no newer list or record has shown it since this check began.
    private func confirm(_ id: String, _ check: UUID) async {
        do {
            let chat = try await api.call("/api/chats/\(id)", query: ["limit":"1"]).object("chat")
            guard checks[id] == check else { return }
            if chats.contains(where: { $0.id == id }) { update(chat) }
        } catch {
            guard checks[id] == check, let e = error as? CoreError, [403,404].contains(e.status) else { return }
            remove(id)
        }
    }

    func search() async {
        hits.removeAll()
        let input = query
        guard input.count >= 2 else { return }
        do {
            try await Task.sleep(for: .milliseconds(350))
            let result = try await api.call("/api/chats/search", "POST", ["query":String(input.prefix(160))])
            if !Task.isCancelled && query == input { hits = Set(result.records("matches").map { $0.text("chatId") }) }
        } catch { report(error) }
    }

    func update(_ chat: Record) {
        guard !chat.id.isEmpty else { return }
        checks[chat.id] = nil
        if let index = chats.firstIndex(where: { $0.id == chat.id }) {
            if let old = chats[index].execution.number("controllerRevision"),
               let next = chat.execution.number("controllerRevision"), next < old { return }
            chats[index] = chat
        } else { chats.insert(chat, at: 0) }
    }

    func remove(_ id: String) {
        if noticeChat == id { noticeChat = nil; notice = nil }
        if selected == id { selected = nil; timeline = Transcript() }
        if transfersOpen == id { transfersOpen = nil }
        if toolsOpen == id { toolsOpen = nil }
        drafts[id] = nil
        waiting[id] = nil
        outbox.forget(id)
        flushDrafts()
        chats.removeAll { $0.id == id }
    }

    func open(_ chat: Record) {
        query = ""
        update(chat)
        selected = chat.id
    }

    func modify(_ chat: Record, fields: [String: Any]) async {
        guard canControl(chat) && !chat.managed else { return }
        do { update(try await api.call("/api/chats/\(chat.id)", "PATCH", fields).object("chat")) }
        catch { report(error) }
    }

    func toggleArchive(_ chat: Record) async {
        guard codeEnabled else { return }
        do {
            let response = try await chat.archiveChange().send(using:api)
            update(response.object("chat"))
        } catch { report(error) }
    }

    func delete(_ chat: Record) async {
        do {
            _ = try await api.call("/api/chats/\(chat.id)", "DELETE")
            remove(chat.id)
        } catch { report(error) }
    }

    func load(_ id: String, older: Bool = false) async {
        guard selected == id else { return }
        var query = ["limit":"80"]
        if older {
            guard !historyLoading, let before = timeline.before else { return }
            query["before"] = before
        }
        let stamp = generation, count = frameCount, request = UUID()
        historyID = request
        historyLoading = true
        if !older { historyFailed = false }
        defer { if historyID == request { historyLoading = false } }
        do {
            let response = try await api.call("/api/chats/\(id)", query: query)
            guard selected == id, stamp == generation, request == historyID, !Task.isCancelled else { return }
            if count == frameCount && !older { update(response.object("chat")) }
            timeline.page(response, older: older, acceptState: count == frameCount)
        } catch {
            guard selected == id, stamp == generation, request == historyID, !Task.isCancelled else { return }
            if let e = error as? CoreError, [403,404].contains(e.status) { remove(id) }
            if !older && selected == id { historyFailed = true }
            // Offline already shows in the chat's banner and empty state; an alert on every chat opened adds nothing.
            if link.online || error is CoreError { report(error) }
        }
    }

    private func reconcile(_ id: String) {
        historyTask?.cancel()
        historyTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { await load(id) }
        }
    }

    private func indexChanged() {
        indexTask?.cancel()
        indexTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { await refresh() }
        }
    }

    func receive(_ frame: Record) {
        let type = frame.text("type")
        let id = frame.text("chatId")
        switch type {
        case "chat.updated":
            let incoming = frame.object("chat")
            let previous = chats.first(where: { $0.id == incoming.id })
            update(incoming)
            if liveAlerts, let updated = chats.first(where: { $0.id == incoming.id }),
               let event = ChatNotice.transition(from:previous,to:updated,selected:selected,quiet:frame.flag("quiet")) {
                noticeChat = updated.id
                notice = event
                noticeID = UUID()
            }
        case "chat.deleted": remove(id)
        case "projects.changed", "models.changed", "code.device.updated", "code.workspace.updated":
            if type == "code.device.updated", !frame.flag("online") {
                if let i = devices.firstIndex(where: { $0.id == frame.text("deviceId") }) {
                    devices[i] = devices[i].merging(["online":false])
                }
            }
            indexChanged()
        case "code.session.updated", "code.queue.updated":
            if let chat = chats.first(where: { $0.id == id }) {
                let keys = ["controller","controllerRevision","connection","stopUnconfirmed","queue"]
                let next = chat.execution.merging(frame.fields.filter { keys.contains($0.key) })
                update(chat.merging(["execution":next.fields]))
                resumeCode(id)
            }
        case "error", "toast":
            if type == "error" || frame.text("level") == "error" { error = frame.text("message", "The server rejected this action.") }
        default: break
        }
        guard !id.isEmpty, id == selected else { return }
        switch type {
        case "pi", "run.snapshot", "run.state", "ui.request", "ui.resolved":
            frameCount += 1
            timeline.frame(frame)
            if type == "run.state", !timeline.running { reconcile(id) }
        case "history.changed": reconcile(id)
        case "command.updated":
            frameCount += 1
            timeline.frame(frame)
            let command = frame.object("command")
            if ["failed","rejected"].contains(command.text("state")) { status = command.text("message","Message failed. Check this conversation before retrying.") }
        default: break
        }
    }

    /// The view owns this task. Changing the active conversation or suspending the app
    /// cancels its socket before any more frames can be applied.
    func follow(_ id: String?, watching deviceID: String?) async {
        #if DEBUG
        if sample {
            connected = true
            timeline = Transcript()
            if let id {
                receive(Record(["type":"run.snapshot","chatId":id,"run":["running":false],
                    "events":[["type":"message_end","message":["role":"user","content":"How far is the trail?","timestamp":1]],
                              ["type":"message_end","message":["role":"assistant","content":"The trail is **1.5 km** long.","timestamp":2]]]]))
            }
            return
        }
        #endif
        let stamp = UUID()
        generation = stamp
        status = ""
        connected = false
        historyTask?.cancel()
        historyLoading = false
        if let id { historyTask = Task { await load(id) } }
        var delay = 1
        while !Task.isCancelled && stamp == generation {
            do {
                let socket = try api.socket()
                socket.resume()
                defer { socket.cancel(with: .goingAway, reason: nil) }
                let heartbeat = Task {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(20))
                        do { try await sendFrame(socket, ["type":"ping"]) }
                        catch { socket.cancel(with: .goingAway, reason: nil); return }
                    }
                }
                defer { heartbeat.cancel() }
                try await withTaskCancellationHandler {
                    try await sendFrame(socket, id.map { ["type":"subscribe", "chatId":$0] } ?? ["type":"ping"])
                    guard !Task.isCancelled, stamp == generation else { return }
                    connected = true
                    if delay > 1 { indexChanged(); if let id { reconcile(id) } }
                    if !outbox.pending.isEmpty { Task { await resend() } }
                    while !Task.isCancelled {
                        let data: Data
                        switch try await socket.receive() {
                        case .data(let bytes): data = bytes
                        case .string(let value): data = Data(value.utf8)
                        @unknown default: continue
                        }
                        guard !Task.isCancelled, stamp == generation, selected == id else { return }
                        delay = 1
                        let frame = try Record(data: data)
                        if frame.text("type") == "code.watch.ready" {
                            var watch = ["type":"code.watch","view":"overview"]
                            if let deviceID { watch = ["type":"code.watch","view":"device","deviceId":deviceID] }
                            else if let id, current?.isCode == true { watch = ["type":"code.watch","view":"session","chatId":id] }
                            try await sendFrame(socket, watch)
                        }
                        receive(frame)
                    }
                } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
            } catch {
                guard !Task.isCancelled, stamp == generation else { return }
                connected = false
                if delay == 1 {
                    do { _ = try await api.call("/api/auth/me") }
                    catch let e as CoreError where e.status == 401 { onExpiry(); return }
                    catch {}
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(20, delay * 2)
            }
        }
    }

    private func sendFrame(_ socket: URLSessionWebSocketTask, _ values: [String:String]) async throws {
        let data = try JSONSerialization.data(withJSONObject: values)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    func typeMessage(_ text: String, in chat: Record, editor: Int) {
        guard !sending.contains(chat.id), editor == composerEpoch[chat.id, default: 0] else { return }
        drafts[chat.id, default: PromptDraft()].updateText(text, revision: chat.execution.number("controllerRevision"))
    }

    private(set) var composerEpoch: [String:Int] = [:]

    func edit(_ chat: Record, _ operation: (inout PromptDraft) -> Void) {
        drafts[chat.id, default: PromptDraft()].edit(revision: chat.execution.number("controllerRevision"), operation)
    }

    /// Shared or generated content for a chat's composer. While a message is being delivered it waits,
    /// never joining the posted body, and becomes the next draft once Core accepts that message.
    func queueDraft(_ chat: Record, text: String, files: [DraftFile] = [], replace: Bool = false) {
        drafts[chat.id, default: PromptDraft()].add(text, files: files, replace: replace,
            pending: sending.contains(chat.id), revision: chat.execution.number("controllerRevision"))
    }

    /// A finished picker import joins whichever draft takes new content now, within that draft's limits.
    func attach(_ file: DraftFile, to chat: Record) throws {
        let receiving = drafts[chat.id]?.receiving(pending: sending.contains(chat.id)) ?? []
        try PromptDraft.limit(receiving + [file])
        queueDraft(chat, text: "", files: [file])
    }

    /// `expecting`: a retry's key. Anything else in the composer by now is left for the person to send.
    func send(_ chat: Record, expecting: String? = nil) async {
        let id = chat.id
        guard var draft = drafts[id], !draft.empty, !sending.contains(id), !draft.conflict, draft.unreadable.isEmpty,
              expecting == nil || draft.key == expecting else { return }
        guard canControl(chat) else {
            if outbox.pending[id] == draft.key { waiting[id] = draft.key }
            return
        }
        flushDrafts()
        sending.insert(id)
        defer {
            sending.remove(id)
            if drafts[id]?.holding == true { drafts[id]?.release() }
        }
        let running = timeline.running
        let key = draft.key
        var posted = false
        do {
            let model = (chat.isCode ? codeModels : models).first { $0.id == chat.text("model") }
            if draft.files.contains(where: \.image), let model, model.fields["vision"] as? Bool == false {
                throw CoreError("Select a model that supports photos before sending.")
            }
            /// The chat as it is now, while this send may go on: still signed in, the same draft key, and for a Code
            /// session the controller and revision the draft was reviewed under. Checked before every upload and
            /// before posting; the first mismatch stops it.
            func current() throws -> Record? {
                guard signedIn(), let latest = chats.first(where: { $0.id == id }), drafts[id]?.key == key else { return nil }
                guard latest.isCode == chat.isCode, !latest.managed, canControl(latest) else {
                    throw CoreError("This conversation changed. Review it before sending.")
                }
                _ = try draft.control(for: latest, controller: controller, device: device(latest))
                return latest
            }
            for i in draft.files.indices where !draft.files[i].image && draft.files[i].uploadedName == nil {
                guard try current() != nil else { return }
                draft.files[i].uploadedName = try await api.upload(draft.files[i], to: id)
                if drafts[id]?.key == key { drafts[id]?.files[i].uploadedName = draft.files[i].uploadedName }
            }
            guard let latest = try current() else { return }
            let body = try outbox.body(id, key: key) {
                try draft.body(for: latest, controller: controller, device: device(latest), running: running)
            }.merging(try draft.control(for: latest, controller: controller, device: device(latest))) { $1 }
            guard signedIn() else { return }
            drafts[id]?.posting(body)
            flushDrafts()
            posted = true
            let result = try await api.call("/api/chats/\(id)/prompt", "POST", body)
            guard result.flag("ok") else { throw CoreError("Delivery is uncertain. Retry the unchanged draft.") }
            outbox.settle(id, key: key, error: nil)
            if drafts[id]?.key == key {
                composerEpoch[id, default: 0] += 1
                drafts[id] = drafts[id]?.next(revision: chats.first { $0.id == id }?.execution.number("controllerRevision"))
                flushDrafts()
            }
            if selected == id { status = ""; reconcile(id) }
        } catch {
            if posted, outbox.settle(id, key: key, error: error) {
                if drafts[id]?.key == key { drafts[id]?.lost() }
                if selected == id { status = "Connection lost while sending. It will be retried once you are back online." }
                // A healthy socket has no reason to reconnect, so retry a few times without one.
                if let delay = outbox.backoff(id, key: key) {
                    retries[id]?.cancel()
                    retries[id] = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(delay))
                        guard !Task.isCancelled, let self, connected, outbox.pending[id] == key, drafts[id]?.key == key,
                              let chat = chats.first(where: { $0.id == id }) else { return }
                        await send(chat, expecting: key)
                    }
                }
                return
            }
            if posted, drafts[id]?.key == key {
                // Core holds another message under this key: the composer offers to send this one as new.
                if (error as? CoreError)?.code == "request_key_reused" { drafts[id]?.reused(); return }
                drafts[id]?.refused()
            }
            report(error)
            if (error as? CoreError)?.code.hasPrefix("controller_") == true { reconcile(id) }
        }
    }

    /// After a reconnect: retries the sends whose outcome is unknown, with their original body.
    func resend() async {
        for (id, key) in outbox.pending where drafts[id]?.key == key {
            if let chat = chats.first(where: { $0.id == id }) { await send(chat, expecting: key) }
        }
    }

    /// A message changed after an earlier version may have been sent goes out as a new message, under a new key.
    /// Content shared meanwhile still waits for a confirmed send.
    func sendAsNew(_ chat: Record) async {
        edit(chat) { _ in }
        await send(chat)
    }

    /// Retries that found their computer away go out once each, when their own session can take them again.
    private func resumeCode(_ only: String? = nil) {
        for (id, key) in waiting where only == nil || only == id {
            guard let chat = chats.first(where: { $0.id == id }), canControl(chat) else { continue }
            waiting[id] = nil
            Task { await send(chat, expecting: key) }
        }
    }

    func action(_ chat: Record, _ endpoint: String, _ body: [String:Any] = [:]) async {
        guard !busy, canControl(chat) else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await api.call("/api/chats/\(chat.id)/\(endpoint)", "POST", body)
            if selected == chat.id {
                status = result.text("stop").isEmpty ? "" : "Stop request · \(result.text("stop"))"
                reconcile(chat.id)
            }
        } catch { report(error) }
    }

    func control(_ chat: Record, take: Bool) async {
        guard let revision = chat.execution.number("controllerRevision"), canControl(chat), !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let response = try await api.call("/api/code/sessions/\(chat.id)/control", "POST",
                ["action":take ? "take" : "return","expectedControllerRevision":revision,"client":controller.fields])
            receive(response.object("session").merging(["type":"code.session.updated"]))
        } catch { report(error); reconcile(chat.id) }
    }
}

#if DEBUG
/// UI fixtures never fall through to a network transport.
private final class TestServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let body: String
        switch url.path {
        case "/api/atlas/status": body = #"{"enabled":true,"team":true,"admissionOpen":true}"#
        case "/api/agents": body = #"{"agents":[{"id":"d5cb3542-eea8-4598-8ff1-8f09649ee943","kind":"atlas","name":"Atlas","state":"active","presence":"idle"}]}"#
        case "/api/attention": body = #"{"items":[{"kind":"task","state":"waiting","key":"sample"}]}"#
        case "/api/agent-tasks": body = #"{"tasks":[]}"#
        case "/api/library": body = #"{"entries":[{"id":"doc","kind":"file","name":"Route notes.txt"}]}"#
        case "/api/project-invitations": body = #"{"invitations":[{"projectId":"invited","projectName":"Alpine routes","invitedBy":"Example"}]}"#
        case "/api/chats/sample/handoff-files": body = #"{"entries":[{"type":"file","name":"Trail.swift","size":12}]}"#
        case "/api/chats/sample/file-transfers": body = #"{"transfers":[]}"#
        case "/api/file-transfer-targets": body = #"{"targets":[]}"#
        case "/api/chats/personal": body = #"{"chat":{"id":"personal","mode":"chat","status":"idle"}}"#
        case "/api/chats/personal/agents":
            body = #"{"agents":[{"chatId":"25d7c288-5af1-46cf-853f-08df973e8958","rootChatId":"personal","parentChatId":"personal","name":"Distance checker","verification":true,"status":"complete","verificationCriteria":["Check the distance"]}]}"#
        case "/api/chats/25d7c288-5af1-46cf-853f-08df973e8958/verification-checks":
            body = #"{"checks":[{"id":"sample-check","name":"Route check","output":"Distance verified"}]}"#
        case "/api/chats/25d7c288-5af1-46cf-853f-08df973e8958/agent-messages": body = #"{"messages":[]}"#
        case "/api/rooms/status": body = #"{"enabled":true}"#
        case "/api/projects/hiking/rooms": body = #"{"rooms":[{"id":"bd5ce597-dcaa-449c-b95e-86a33352d804","title":"Trail crew","unread":1}]}"#
        case "/api/rooms/bd5ce597-dcaa-449c-b95e-86a33352d804": body = #"{"room":{"id":"bd5ce597-dcaa-449c-b95e-86a33352d804","projectId":"hiking","title":"Trail crew","can":{"post":true}}}"#
        case "/api/rooms/bd5ce597-dcaa-449c-b95e-86a33352d804/prefs": body = #"{"prefs":{"level":"mentions"}}"#
        case "/api/rooms/bd5ce597-dcaa-449c-b95e-86a33352d804/messages":
            body = #"{"messages":[{"id":"10c6ef73-c447-45be-b043-08879233922b","roomId":"bd5ce597-dcaa-449c-b95e-86a33352d804","seq":1,"senderName":"Casey","senderKind":"person","body":"Meet at the trailhead."}]}"#
        case "/api/agent-routines": body = #"{"routines":[]}"#
        default:
            if url.path.hasSuffix("/prompt") { body = #"{"ok":true}"# }
            else { body = "{}" }
        }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
        client.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client.urlProtocol(self,didLoad:Data(body.utf8))
        client.urlProtocolDidFinishLoading(self)
    }
}
#endif
