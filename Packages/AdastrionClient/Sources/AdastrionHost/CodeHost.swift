// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// This computer as an Adastrion Code host: it keeps the device channel open, starts Pi sessions in registered folders
/// when Core asks (only where the person turned App control on here), relays their events, answers Core's file calls
/// and lets Pi reach Core through a loopback gateway. All state lives on `queue`.
public final class CodeHost { // not "Host": Foundation has one on macOS
    public struct SessionStatus: Identifiable, Equatable {
        public let id: String, folder: String, running: Bool, ready: Bool, questions: Int, generation: Int
        /// Something runs, starts or waits to (a prompt admitted, Pi starting): Stop has work to do.
        public let busy: Bool
        public let controller: String?, lastError: String?
    }
    /// A folder as it counts here now (a grant turned off here is off, whatever was saved or Core has), and why its
    /// last change did not reach the disk or Core.
    public struct FolderStatus: Identifiable, Equatable {
        public let folder: HostState.Folder, syncError: String?
        public var id: String { folder.id }
    }
    public struct Status: Equatable {
        public var connection = "Not connected"
        public var online = false
        public var updateHold = false
        public var busy = false
        public var agentLimit = 0
        public var waiting = 0
        public var sessions: [SessionStatus] = []
        public var folders: [FolderStatus] = []
        public var lastError: String?
        public init() {}
    }

    /// Capabilities this host declares: Core sends only what they cover.
    public static let capabilities = ["replication", "control", "controller.apple", "files", "file-transfers", "sessions.start", "sessions.start.config", "atlas.delegation", "atlas.takeover", "atlas.answers", "atlas.reach", "session.helpers", "session.settings", "parallel", "folders.hold", "update.hold", "update.status"]

    public let queue = DispatchQueue(label: "adastrion.host")
    public let link: CoreLink
    let version: String
    let permissionScope = UUID()
    var channel: Channel!
    var gateway: Loopback!
    var slots = AgentSlots()
    private var updateHold = false
    private var updateState = "manual"
    private var automaticUpdates = false
    private var updateVersion: String?
    private var checkedAt: Date?
    var updateReport: Frame {
        var info: Frame = ["state":updateState, "installed":version,"platform":"macos","auto":automaticUpdates,
                           "channel":"stable","updateHold":updateHold]
        info["version"] = updateVersion
        if let checkedAt { info["lastCheckAt"] = ISO8601DateFormatter().string(from:checkedAt) }
        if updateHold { info["waiting"] = "server_hold" }
        else if updateState == "staged" && workInProgress { info["waiting"] = "busy" }
        return info
    }
    var workInProgress: Bool {
        !starting.isEmpty || sessions.values.contains { $0.busy || !$0.questions.isEmpty } ||
            slots.holds.values.contains { $0.expiry > Date() }
    }
    public func reportUpdate(_ state: String, version: String? = nil, automatic: Bool) {
        queue.async { [self] in
            updateState = state
            updateVersion = version
            automaticUpdates = automatic
            if ["available","current"].contains(state) { checkedAt = Date() }
            notifyUpdater()
        }
    }
    private func notifyUpdater() {
        if channel.agreed.contains("update.status") { channel.send(["type":"update.status","update":updateReport],windowed:false) }
    }
    public var canUpdate: Bool { queue.sync { !updateHold && !workInProgress } }
    var reportScheduled = false
    var limitsFile: URL!
    var sessions: [String: Session] = [:]
    var byKey: [String: (session: Session, kind: String)] = [:]
    var calls: [String: (Frame) -> Void] = [:]
    var commandChunks: [String: [Frame]] = [:]
    var folders: [HostState.Folder] = []
    /// What was turned off or forgotten here (HostState.denied), counted over the saved folders and Core from that
    /// moment until a newer enable (or the folder's removal) clears it.
    private var denials: [String: HostState.Denial] = [:]
    /// The latest folder change's revision.
    private var revision = 0
    /// This computer's own saves of `denials`, one after another and apart from the folder changes waiting on Core.
    private var writes: Task<Void, Never>?
    private var writeError: String?
    private var syncErrors: [String: String] = [:]
    /// Sign-out, Quit or the command's exit is under way: nothing starts or runs any more.
    private(set) var closing = false
    /// session/start calls in progress per chat: a repeat for the same target waits for the same session.
    var starting: [String: (target: String, replies: [(Result<Frame, HostError>) -> Void])] = [:]
    private var installing: Task<PiRuntime, Error>?
    private var tail: Task<Void, Never>?
    private var lastError: String?
    /// Called on `queue` whenever the status changes.
    public var onChange: (Status) -> Void = { _ in }

    /// Only for a sign-in the person at this computer accepted: nothing registers, grants or connects before that.
    public init(link: CoreLink, version: String) async throws {
        let state = await link.state
        guard state.accepted else { throw HostError("not_accepted", "This sign-in was not accepted on this computer. Sign in again.") }
        try HomeLock.acquire()
        self.link = link
        self.version = version
        folders = state.folders
        denials = state.denied ?? [:]
        revision = denials.values.flatMap { [$0.app, $0.atlas, $0.forget].compactMap { $0 } }.max() ?? 0
        let identity = sha256Hex(Data((state.server + "/" + state.deviceId).utf8))
        limitsFile = HostPaths.home.appendingPathComponent("limits-" + identity + ".json")
        slots.settings = try? JSONDecoder().decode(AgentSlots.Settings.self, from: Data(contentsOf: limitsFile))
        channel = Channel(queue: queue, link: link, version: version, capabilities: Self.capabilities)
        gateway = try Loopback { [weak self] req, reply in self?.gate(req, reply) }
        channel.update = { [weak self] in self?.updateReport ?? [:] }
        channel.onFrame = { [weak self] in self?.handle($0) }
        channel.onState = { [weak self] state in
            guard let self else { return }
            slots.negotiated = state == .online && channel.agreed.contains("parallel")
            if state != .online { sessions.values.forEach { $0.disconnected() }; commandChunks = [:] }
            // a grant turned off in an app while this computer was away counts from now
            else { Task { try? await self.sync() } }
            if case .stopped(let reason) = state { lastError = reason }
            changed()
        }
        // signed out on Adastrion: no run of this computer's outlives it
        channel.onRevoked = { [weak self] in self?.closing = true; self?.sessions.values.forEach { $0.revoke(); $0.stop([:], by: "host") } }
        channel.sessions = { [weak self] in self?.sessions.values.map(\.hello) ?? [] }
        queue.sync { restore(server: state.server, deviceId: state.deviceId); enforce() }
    }

    /// Sessions of an earlier run for this sign-in (server and device): listed in the hello so Core keeps them, resumed
    /// in Pi on their next prompt. Another sign-in's stay on disk, unseen; one this version cannot read (an older or
    /// newer format, damaged) is set aside in quarantine, never dropped and never given to this sign-in.
    private func restore(server: String, deviceId: String) {
        let root = HostPaths.home.appendingPathComponent("sessions")
        var aside = 0
        for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where !dir.lastPathComponent.hasPrefix(".") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let meta = try? JSONDecoder().decode(Session.Meta.self, from: data), meta.format ?? 1 <= Session.format,
                  Wire.validId(meta.chatId), dir.lastPathComponent == meta.chatId else {
                if quarantine(dir) { aside += 1 }
                continue
            }
            guard meta.server == server, meta.deviceId == deviceId, let s = try? Session(host: self, meta: meta, fresh: false) else { continue }
            sessions[meta.chatId] = s
        }
        if aside > 0 { lastError = "\(aside) session folder(s) this version cannot read were set aside in \(HostPaths.home.appendingPathComponent("quarantine").path)." }
    }

    /// Moves a session folder out of the way, kept for whoever wants to look at it.
    @discardableResult
    func quarantine(_ dir: URL) -> Bool {
        guard let q = try? HostPaths.directory(HostPaths.home.appendingPathComponent("quarantine")) else { return false }
        return rename(dir.path, q.appendingPathComponent("\(dir.lastPathComponent)-\(Int(Date().timeIntervalSince1970))").path) == 0
    }

    public func start() { queue.async { self.channel.start() } }
    public func stop() { queue.async { self.channel.stop() } }

    /// Ends this host's work for sign-out, Quit and the command's exit: nothing starts any more, starts in progress
    /// fail, every Pi ends and its tree is swept, then the channel and the gateway close. Await it before the process
    /// exits or the host is dropped; false when `timeout` passed first or a sweep could not confirm a tree empty (some
    /// of Pi's processes may be left).
    public func shutdown(timeout: TimeInterval = 10) async -> Bool {
        let done: Bool = await withCheckedContinuation { cont in
            let lock = NSLock()
            var over = false
            let end = { (ok: Bool) in
                lock.lock(); defer { lock.unlock() }
                if !over { over = true; cont.resume(returning: ok) }
            }
            // its own clock: nothing on the host's queue holds up the deadline
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { end(false) }
            queue.async { [self] in
                closing = true
                for (_, s) in starting { s.replies.forEach { $0(.failure(HostError("device_offline", "This computer stopped hosting Code work."))) } }
                starting = [:]
                var left = sessions.count, clean = true
                if left == 0 { return end(true) }
                for s in sessions.values { s.shutdown { ok in clean = clean && ok; left -= 1; if left == 0 { end(clean) } } }
            }
        }
        let close = { [self] in
            channel.stop()
            if gateway != nil { gateway.stop(); gateway = nil }
            sessions.values.forEach(unregister)
            sessions = [:]
            changed()
        }
        // past the deadline the answer never waits for the queue
        guard done else { queue.async(execute: close); return false }
        queue.sync(execute: close)
        return true
    }

    public var status: Status { queue.sync { snapshot() } }

    func snapshot() -> Status {
        var s = Status()
        switch channel.state {
        case .online: s.connection = "Online"; s.online = true
        case .connecting: s.connection = "Connecting…"
        case .offline(let why): s.connection = why
        case .stopped(let why): s.connection = why
        }
        s.updateHold = updateHold
        s.busy = workInProgress
        s.agentLimit = slots.negotiated ? slots.limit : 0
        s.waiting = slots.waiting.count
        s.lastError = lastError
        // a Forget not taken by Core yet shows from its saved record, after a relaunch and a failed retry too
        s.folders = folders.map { FolderStatus(folder: $0, syncError: syncErrors[$0.id] ?? (denials[$0.id]?.forget != nil ? Self.notForgotten : nil)) }
        s.sessions = sessions.values.sorted { $0.meta.startedAt > $1.meta.startedAt }.map {
            SessionStatus(id: $0.chatId, folder: folder($0.meta.workspaceId)?.name ?? "Removed folder", running: $0.running, ready: $0.ready,
                          questions: $0.questions.count, generation: $0.generation, busy: $0.busy,
                          controller: ($0.controller?["controller"] as? Frame)?["kind"] as? String, lastError: $0.lastError)
        }
        return s
    }

    func changed() { onChange(snapshot()); reportAgents() }

    static let notForgotten = "Sync failed. Not forgotten yet (its work stays off): Adastrion has not removed it; it is asked again at every sync."

    func folder(_ id: String) -> HostState.Folder? { folders.first { $0.id == id } }

    /// Why Core's work may not go into `workspaceId` now (nil: it may): not registered here, App control (for Atlas,
    /// also Atlas delegation) off here, or the folder at its path is not the one registered.
    func allowed(_ workspaceId: String, atlas: Bool = false) -> HostError? {
        if closing { return HostError("device_offline", "This computer stopped hosting Code work.") }
        guard let f = folder(workspaceId) else { return HostError("registration_disabled", "This folder is not registered on this computer.") }
        guard f.appControl else { return HostError("registration_disabled", "App control is off for this folder on this computer.") }
        if atlas && !f.atlasDelegation { return HostError("registration_disabled", "Atlas delegation is off for this folder on this computer.") }
        do { try Folders.verify(f.path, id: f.canonicalId) } catch { return error as? HostError }
        return nil
    }

    func register(_ s: Session) {
        byKey[s.keys.model] = (s, "model")
        byKey[s.keys.internal] = (s, "internal")
    }
    func unregister(_ s: Session) { byKey = byKey.filter { $0.value.session !== s } }

    func refuse(_ commandId: String?, _ code: String, _ message: String) {
        channel.send(["type": "error", "code": code, "message": message, "ref": commandId ?? "command"])
    }

    /// Node and Pi, installed once however many sessions start at the same time.
    func runtime() async throws -> PiRuntime {
        let task: Task<PiRuntime, Error> = queue.sync {
            if let installing { return installing }
            let t = Task { try await PiRuntime.ensure() }
            installing = t
            return t
        }
        do { return try await task.value } catch {
            queue.sync { if installing == task { installing = nil } }
            throw error
        }
    }

    func extensionPath() async throws -> URL {
        if let custom = ProcessInfo.processInfo.environment["ADASTRION_PI_EXTENSION"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return try await PiExtension.fetch(link)
    }

    // MARK: Core's frames

    func handle(_ f: Frame) {
        let type = f["type"] as? String ?? ""
        let session = (f["chatId"] as? String).flatMap { sessions[$0] }
        let unknown = { (ref: Any?) in self.channel.send(["type": "error", "code": "unknown_session", "message": "This computer has no such session.", "ref": ref ?? "session"]) }
        switch type {
        case "update.hold":
            guard let hold = Session.boolean(f["hold"]) else { return }
            updateHold = hold
            notifyUpdater()
            changed()
        case "rpc.req": request(f)
        case "rpc.res": if let id = f["id"] as? String { calls.removeValue(forKey: id)?(f) }
        case "command": command(f)
        case "answer": if let session { session.answer(f) } else { unknown(f["requestKey"]) }
        case "stop": if let session { session.stop(f) } else { unknown(f["requestKey"]) }
        case "controller":
            // an older revision arriving late never replaces a newer one
            guard let session, (f["controllerRevision"] as? Int ?? 0) >= (session.controller?["controllerRevision"] as? Int ?? -1) else { return }
            session.controller = f
            changed()
        case "reconfigure":
            // settings for another engine than the current one are not this one's
            if let session, f["generation"] as? Int == session.generation, let config = f["config"] as? Frame {
                session.meta.config = try? JSONSerialization.data(withJSONObject: config); try? session.save()
            }
        case "session.resume":
            guard let session, let c = f["cursor"] as? Frame, let r = f["replica"] as? Frame else { return }
            session.resume(cursor: (c["generation"] as? Int ?? 0, c["seq"] as? Int ?? 0),
                           replica: .init(generation: r["generation"] as? Int ?? 0, offset: r["offset"] as? Int ?? 0, sha256: r["sha256"] as? String ?? ""))
        case "replicate.ack": session?.replicated(f)
        case "error":
            let ref = f["ref"] as? String ?? ""
            if ref.hasPrefix("replicate:") { sessions[String(ref.dropFirst(10))]?.replicated(["generation": 0, "offset": 0, "sha256": ""]) }
            lastError = f["message"] as? String
            changed()
        default: break // release, update.hold: nothing to do here
        }
    }

    /// A command's payload inline or joined from its chunks (at most 32 MiB). A chunk 0 again starts the command over;
    /// chunks of one command must agree on its generation and kind. Partial commands end with their connection.
    private func command(_ f: Frame) {
        guard let chatId = f["chatId"] as? String, let id = f["commandId"] as? String else { return }
        guard Wire.validId(id) else { return refuse(nil, "bad_frame", "The command id is malformed.") }
        guard f["kind"] as? String == "prompt" else { return refuse(id, "unsupported", "This host takes prompts only.") }
        guard let session = sessions[chatId] else { return refuse(id, "unknown_session", "This computer has no such session.") }
        if let payload = f["payload"] as? Frame { return session.command(f, payload: payload) }
        var parts = f["index"] as? Int == 0 ? [] : commandChunks[id, default: []]
        parts.append(f)
        let size = parts.reduce(0) { $0 + (($1["data"] as? String)?.count ?? 0) }
        guard parts.count - 1 == f["index"] as? Int, size <= 44 * 1024 * 1024,
              parts.allSatisfy({ $0["generation"] as? Int == f["generation"] as? Int && $0["chatId"] as? String == chatId }) else {
            commandChunks[id] = nil
            return refuse(id, "bad_frame", "The prompt's chunks arrived out of order.")
        }
        guard f["last"] as? Bool == true else { commandChunks[id] = parts; return }
        commandChunks[id] = nil
        let body = parts.compactMap { Data(base64Encoded: $0["data"] as? String ?? "") }.reduce(Data(), +)
        guard let payload = (try? JSONSerialization.jsonObject(with: body)) as? Frame else { return refuse(id, "bad_frame", "The prompt is not JSON.") }
        session.command(f, payload: payload)
    }

    private func request(_ f: Frame) {
        guard let id = f["id"] as? String, let method = f["method"] as? String else { return }
        let params = f["params"] as? Frame ?? [:]
        let reply: (Result<Frame, HostError>) -> Void = { [self] r in
            switch r {
            case .success(let result): channel.send(["type": "rpc.res", "id": id, "ok": true, "result": result], windowed: false)
            case .failure(let e): channel.send(["type": "rpc.res", "id": id, "ok": false, "error": ["code": e.code, "message": String(e.message.prefix(2000))]], windowed: false)
            }
        }
        switch method {
        case "device/settings", "agents/stop-all", "folder/hold", "folder/release":
            do { reply(.success(try parallelRequest(method,params))) }
            catch { reply(.failure(error as? HostError ?? HostError("internal","Could not save agent settings."))) }
        case "session/settings":
            guard let chat = params["chatId"] as? String, let s = sessions[chat] else {
                return reply(.failure(HostError("unknown_session", "No such session here.")))
            }
            if let e = allowed(s.meta.workspaceId) { return reply(.failure(e)) }
            s.settings(params, reply)
        case "session/start": startSession(f["chatId"] as? String ?? "", params, reply)
        case "files/get", "files/diff", "files/changes", "files/export", "files/export-read",
             "files/import", "files/import-write", "files/import-commit", "files/import-cancel":
            guard let s = (f["chatId"] as? String).flatMap({ sessions[$0] }) else { return reply(.failure(HostError("not_found", "This computer has no such session."))) }
            files(method, id: id, session: s, params: params, reply)
        default: reply(.failure(HostError("unknown_method", "This host does not answer \(method).")))
        }
    }

    // MARK: sessions

    /// Core's session/start. A repeat for the same chat and target (a retry after a lost answer) gets the same session,
    /// worktree included; another target is refused. The grants are read fresh from Core first and checked again when
    /// the folder (or worktree) is ready: a start that lost its grant or folder meanwhile makes nothing.
    private func startSession(_ chatId: String, _ p: Frame, _ reply: @escaping (Result<Frame, HostError>) -> Void) {
        guard Wire.validId(chatId), let workspaceId = p["workspaceId"] as? String else { return reply(.failure(HostError("bad_request", "Name the session and its folder."))) }
        let mode = p["mode"] as? String ?? "direct"
        let base = p["base"] as? String
        guard ["direct", "worktree"].contains(mode), mode == "worktree" || base == nil else { return reply(.failure(HostError("bad_request", "mode is direct or worktree; a base is for worktrees."))) }
        let helper: Session.Helper?
        if let raw = p["helper"] {
            guard let h = raw as? Frame, let leadId = h["leadChatId"] as? String, let kind = h["kind"] as? String,
                  kind == "look" || kind == "work", chatId != leadId, mode == "direct", p["atlas"] as? Bool != true,
                  let lead = sessions[leadId], !lead.meta.atlas, lead.meta.helper == nil, lead.meta.mode == "direct",
                  lead.meta.workspaceId == workspaceId, lead.meta.cwdId == folder(workspaceId)?.canonicalId else {
                return reply(.failure(HostError("bad_request", "A helper needs a direct lead in the same folder.")))
            }
            helper = .init(leadChatId: leadId, kind: kind)
        } else { helper = nil }
        let atlas = p["atlas"] as? Bool == true
        let target = "\(workspaceId)/\(mode)/\(base ?? "")/\(atlas)/\(helper?.leadChatId ?? "")/\(helper?.kind ?? "")"
        if let pending = starting[chatId] {
            guard pending.target == target else { return reply(.failure(HostError("session_exists", "This chat is being started for another folder."))) }
            starting[chatId]?.replies.append(reply)
            return
        }
        if let s = sessions[chatId] {
            guard s.meta.workspaceId == workspaceId, s.meta.mode == mode, s.meta.helper == helper, s.meta.atlas == atlas else { return reply(.failure(HostError("session_exists", "This chat already has another session on this computer."))) }
            if let e = allowed(workspaceId, atlas: atlas) { return reply(.failure(e)) }
            return reply(.success(result(s)))
        }
        if closing { return reply(.failure(HostError("device_offline", "This computer stopped hosting Code work."))) }
        // a folder of this chat left by another sign-in or a version that cannot read it: set aside, never reused
        let old = HostPaths.home.appendingPathComponent("sessions/\(chatId)")
        if FileManager.default.fileExists(atPath: old.path), !quarantine(old) {
            return reply(.failure(HostError("workspace_unavailable", "This computer could not set aside an earlier session of this chat.")))
        }
        starting[chatId] = (target, [reply])
        let config = p["config"] as? Frame
        let finish = { [self] (r: Result<Frame, HostError>) -> Void in for done in starting.removeValue(forKey: chatId)?.replies ?? [] { done(r) } }
        Task {
            do {
                try await sync()
                guard let folder = try queue.sync(execute: { () throws -> HostState.Folder? in
                    if let e = allowed(workspaceId, atlas: atlas) { throw e }
                    return folder(workspaceId)
                }) else { throw HostError("registration_disabled", "This folder is not registered on this computer.") }
                let w = mode == "worktree" ? try Git.worktree(folder.path, chatId: chatId, base: base) : nil
                let cwd = w?.cwd ?? folder.path
                let tree = Git.snapshot(cwd)
                let state = await link.state
                queue.async { [self] in
                    // forgotten, turned off or replaced while the worktree or snapshot was made
                    if let e = allowed(workspaceId, atlas: atlas) {
                        if let w, let root = Git.root(folder.path) { Git.removeWorktree(w.path, root: root) }
                        return finish(.failure(e))
                    }
                    var meta = Session.Meta(chatId: chatId, workspaceId: workspaceId, cwd: cwd, server: state.server, deviceId: state.deviceId)
                    meta.cwdId = Folders.identity(cwd)
                    meta.mode = mode
                    meta.worktree = w.map { .init(path: $0.path, branch: $0.branch, base: $0.base) }
                    meta.atlas = atlas
                    meta.helper = helper
                    meta.startTree = tree
                    meta.config = config.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                    do {
                        let s = try Session(host: self, meta: meta)
                        sessions[chatId] = s
                        finish(.success(result(s)))
                        channel.send(["type": "session.open", "chatId": chatId])
                        changed()
                    } catch { finish(.failure(HostError("workspace_unavailable", error.localizedDescription))) }
                }
            } catch let e as HostError { queue.async { finish(.failure(e)) } }
            catch { queue.async { finish(.failure(HostError("workspace_unavailable", error.localizedDescription))) } }
        }
    }

    /// session/start's answer for `s`, the same every time it is asked for.
    private func result(_ s: Session) -> Frame {
        var r: Frame = ["session": ["chatId": s.chatId, "generation": s.generation, "workspaceId": s.meta.workspaceId, "mode": s.meta.mode, "cwd": s.meta.cwd]]
        if let w = s.meta.worktree { r["worktree"] = ["path": w.path, "branch": w.branch, "base": w.base] }
        return r
    }

    /// Stops every session's run on this computer.
    public func stopAll() { queue.async { self.sessions.values.forEach { $0.stop([:], by: "host") } } }

    // MARK: folders

    /// Folder changes one at a time (registration, grants, forget, the sync with Core), so a late answer from Core never
    /// undoes a newer change here.
    private func serial<T>(_ body: @escaping () async throws -> T) async throws -> T {
        let task: Task<T, Error> = queue.sync {
            let previous = tail
            let t = Task { _ = await previous?.value; return try await body() }
            tail = Task { _ = try? await t.value }
            return t
        }
        return try await task.value
    }

    /// The saved folders as the queue sees them, with what was turned off or forgotten here off; the run of a session
    /// whose folder lost App control stops.
    private func publish() async {
        let all = await link.state.folders
        queue.sync { folders = all; enforce() }
    }

    /// On the queue: the denials applied, and what they no longer cover stopped.
    private func enforce() {
        folders = folders.map { $0.counting(denials[$0.id]) }
        for s in sessions.values where allowed(s.meta.workspaceId, atlas: s.atlasTurn) != nil {
            s.revoke() // what was queued for Pi does not reach it
            if s.busy { s.stop([:], by: "host") }
        }
        changed()
    }

    /// A folder change's revision: newer than every earlier one.
    private func next() -> Int { queue.sync { revision += 1; return revision } }

    /// Off (or being forgotten) here at once, and saved at once: before, and whatever happens to, the request to Core.
    @discardableResult
    private func deny(_ id: String, app: Bool = false, atlas: Bool = false, forget: Bool = false) -> Int {
        queue.sync {
            revision += 1
            var d = denials[id] ?? .init()
            if app || forget { d.app = revision }
            if atlas || forget { d.atlas = revision }
            if forget { d.forget = revision }
            denials[id] = d
            saveDenials()
            enforce()
            return revision
        }
    }

    /// What a change of revision `rev` turned on (or added again) no longer off here, unless changed again since.
    static func lift(_ d: inout HostState.Denial?, app: Bool = false, atlas: Bool = false, forget: Bool = false, before rev: Int) {
        guard var x = d else { return }
        if app, let r = x.app, r < rev { x.app = nil }
        if atlas, let r = x.atlas, r < rev { x.atlas = nil }
        if forget, let r = x.forget, r < rev { x.forget = nil }
        d = x.isEmpty ? nil : x
    }

    /// On the queue: `denials` saved after the saves before it, never behind a request to Core.
    private func saveDenials() {
        let previous = writes
        writes = Task { [self] in
            await previous?.value
            let d = queue.sync { denials }
            do {
                try await link.update { $0.denied = d.isEmpty ? nil : d }
                queue.sync { writeError = nil }
            } catch { queue.sync { writeError = error.localizedDescription } }
        }
    }

    /// Waits for this computer's saves of what was turned off or forgotten here: why the last one failed, if it did.
    /// Quit awaits it.
    public func flush() async -> String? {
        await queue.sync { writes }?.value
        return queue.sync { writeError }
    }

    /// Core no longer has these folders: forgotten here, with what was turned off on them.
    private func drop(_ ids: Set<String>) async throws {
        guard !ids.isEmpty else { return }
        try await link.update { state in
            state.folders.removeAll { ids.contains($0.id) }
            for id in ids { state.denied?[id] = nil }
        }
        queue.sync { for id in ids { denials[id] = nil; syncErrors[id] = nil } }
    }

    /// Core's registrations and this computer's brought in line, as the companion does: one Core no longer has is
    /// dropped here, one being forgotten is removed again, a grant stays on here only while Core has it on too, and one
    /// off here but on at Core is turned off there. At every connect and before every start, launch and file call.
    func sync() async throws {
        try await serial { [self] in
            let r = try await link.device("GET", "/api/code/device/workspaces")
            var remote: [String: Frame] = [:]
            for w in r["workspaces"] as? [Frame] ?? [] { if let id = w["id"] as? String { remote[id] = w } }
            let denied = queue.sync { denials }
            let local = await link.state.folders
            var gone = Set(local.map(\.id)).subtracting(remote.keys)
            // a Forget Core has not taken yet: asked again, done only once Core no longer has the folder
            for (id, d) in denied where d.forget != nil && remote[id] != nil {
                do { _ = try await link.device("DELETE", "/api/code/device/workspaces/\(id)"); gone.insert(id) }
                catch let e as HostError where e.status == 404 { gone.insert(id) }
                catch {}
            }
            var told: Set<String> = []
            for f in local where !gone.contains(f.id) {
                guard let w = remote[f.id] else { continue }
                let d = denied[f.id]
                var patch: Frame = [:]
                if w["appControl"] as? Bool == true, !f.appControl || d?.app != nil || d?.forget != nil { patch["appControl"] = false }
                if w["atlasDelegation"] as? Bool == true, !f.atlasDelegation || d?.atlas != nil || d?.forget != nil { patch["atlasDelegation"] = false }
                if !patch.isEmpty, (try? await link.device("PATCH", "/api/code/device/workspaces/\(f.id)", body: patch)) == nil { continue }
                // a folder still being forgotten keeps its warning
                if d?.forget == nil { told.insert(f.id) }
            }
            try await drop(gone)
            try await link.update { state in
                state.folders = state.folders.map { f in
                    guard let w = remote[f.id] else { return f }
                    var f = f
                    f.appControl = f.appControl && w["appControl"] as? Bool == true
                    f.atlasDelegation = f.atlasDelegation && w["atlasDelegation"] as? Bool == true
                    return f
                }
            }
            // what failed to reach the disk or Core earlier has now
            queue.sync { for id in told { syncErrors[id] = nil } }
            await publish()
        }
    }

    /// Registers a folder with Core and keeps it here with its identity; `bookmark` is the Mac's security-scoped one.
    /// Both grants are off unless this computer already held them for this same folder, Core still has them and
    /// nothing turned them off here. Added again, an earlier Forget no longer counts.
    public func addFolder(_ url: URL, bookmark: Data? = nil) async throws -> HostState.Folder {
        let rev = next()
        return try await serial { [self] in
            guard let path = Folders.realPath(url.path), let identity = Folders.identity(path) else { throw HostError("not_a_folder", "Choose a folder.") }
            guard !Folders.within(path, Folders.hostHome) else { throw HostError("forbidden_path", "That folder holds the Adastrion host's own state. Choose another.") }
            var body: Frame = ["displayPath": path, "canonicalId": identity, "name": String(URL(fileURLWithPath: path).lastPathComponent.prefix(80))]
            if let root = Git.root(path) { body["gitRoot"] = root }
            let r = try await link.device("POST", "/api/code/device/workspaces", body: body)
            guard let w = r["workspace"] as? Frame, let id = w["id"] as? String else { throw HostError("bad_response", "Core sent no folder.") }
            let had = await link.state.folders.first { $0.id == id && $0.path == path && $0.canonicalId == identity }
            let d = queue.sync { denials[id] }
            var folder = HostState.Folder(id: id, path: path, name: w["name"] as? String ?? body["name"] as! String)
            folder.bookmark = bookmark ?? had?.bookmark
            folder.canonicalId = identity
            folder.appControl = had?.appControl == true && w["appControl"] as? Bool == true && d?.app == nil && d?.forget == nil
            folder.atlasDelegation = had?.atlasDelegation == true && w["atlasDelegation"] as? Bool == true && d?.atlas == nil && d?.forget == nil
            try await link.commit { state in
                state.folders.removeAll { $0.id == id }
                state.folders.append(folder)
                var x = state.denied?[id]
                Self.lift(&x, forget: true, before: rev)
                state.denied?[id] = x
            }
            queue.sync { Self.lift(&denials[id], forget: true, before: rev); saveDenials() }
            await publish()
            return folder
        }
    }

    /// Turns App control or Atlas delegation on or off. Call only after the person at this computer confirmed it:
    /// Core takes a grant turned on only from the device itself. Off counts here and is saved at once, and stays off
    /// whatever then fails (thrown as sync_failed, and shown with the folder until a later sync gets through); on counts
    /// only once Core has it and it is saved, and never over an Off or Forget made after it. Core's answer never turns
    /// on what this computer has not.
    public func setGrants(_ id: String, appControl: Bool? = nil, atlasDelegation: Bool? = nil) async throws {
        let off = appControl == false || atlasDelegation == false, on = appControl == true || atlasDelegation == true
        let rev = off ? deny(id, app: appControl == false, atlas: atlasDelegation == false) : next()
        // the Off on disk before anything waits on Core
        let unsaved = off ? await flush() : nil
        try await serial { [self] in
            guard let folder = await link.state.folders.first(where: { $0.id == id }) else { throw HostError("not_found", "Unknown folder.") }
            if on {
                guard queue.sync(execute: { denials[id]?.forget == nil }) else { throw HostError("not_found", "This folder is being forgotten.") }
                try Folders.verify(folder.path, id: folder.canonicalId)
            }
            var body: Frame = [:]
            if let appControl { body["appControl"] = appControl }
            if let atlasDelegation { body["atlasDelegation"] = atlasDelegation }
            var failure: Error? = unsaved.map { HostError("save_failed", "Not saved on this computer: \($0)") }
            do {
                let w = try await link.device("PATCH", "/api/code/device/workspaces/\(id)", body: body)["workspace"] as? Frame ?? [:]
                // kept only once saved: a grant that goes up never counts unsaved
                try await link.commit { state in
                    guard let i = state.folders.firstIndex(where: { $0.id == id }) else { return }
                    state.folders[i].appControl = w["appControl"] as? Bool == true && (appControl ?? state.folders[i].appControl)
                    state.folders[i].atlasDelegation = w["atlasDelegation"] as? Bool == true && (atlasDelegation ?? state.folders[i].atlasDelegation)
                    var x = state.denied?[id]
                    Self.lift(&x, app: appControl == true, atlas: atlasDelegation == true, before: rev)
                    state.denied?[id] = x
                }
                queue.sync {
                    Self.lift(&denials[id], app: appControl == true, atlas: atlasDelegation == true, before: rev)
                    if on { saveDenials() }
                    if failure == nil { syncErrors[id] = nil }
                }
            } catch { failure = failure ?? error }
            if let failure, !on {
                let message = "Off on this computer, but not saved or not at Adastrion yet: \(failure.localizedDescription)"
                queue.sync { syncErrors[id] = "Sync failed. " + message }
                await publish()
                throw HostError("sync_failed", message)
            }
            await publish()
            if let failure { throw failure }
        }
    }

    /// Stops the folder's sessions and ends their Pi, removes its registration on Core and forgets it here. It stops
    /// counting here, and that is saved, first, so a start still in progress makes nothing; until Core has removed it,
    /// it stays listed with both grants off (removed again at every sync) and the error.
    public func forget(_ id: String) async throws {
        deny(id, forget: true)
        queue.sync { sessions.values.filter { $0.meta.workspaceId == id }.forEach { $0.stop([:], by: "host"); $0.close() } }
        let unsaved = await flush()
        try await serial { [self] in
            do {
                do { _ = try await link.device("DELETE", "/api/code/device/workspaces/\(id)") }
                catch let e as HostError where e.status == 404 {}
                try await drop([id])
            } catch {
                let why = [unsaved, error.localizedDescription].compactMap { $0 }.joined(separator: " ")
                queue.sync { syncErrors[id] = "Sync failed. Not forgotten yet (its work stays off): \(why)" }
                await publish()
                throw HostError("sync_failed", "Its work is off on this computer, but it was not forgotten: \(why)")
            }
            await publish()
        }
    }

    // MARK: gateway for Pi

    private func gate(_ req: Loopback.Request, _ reply: Loopback.Reply) {
        let key = req.headers["authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil } ?? ""
        let entry = queue.sync { byKey[key] }
        let want = req.path == "/v1/chat/completions" ? "model" : req.path.hasPrefix("/internal/") ? "internal" : "none"
        guard let entry, entry.kind == want else {
            return reply.json(401, want == "model" ? ["error": ["message": "Not a key of this session.", "type": "unauthorized", "code": "unauthorized"]]
                                                   : ["error": "unauthorized", "message": "Not a key of this session."])
        }
        let (chatId, generation) = queue.sync { (entry.session.chatId, entry.session.generation) }
        if want == "model" { return model(req, reply, chatId: chatId, generation: generation) }
        let method = String(req.path.dropFirst("/internal/".count))
        guard method.range(of: #"^[a-z][a-z0-9_-]*(/[a-z][a-z0-9_-]*)*$"#, options: .regularExpression) != nil, method.count <= 128 else {
            return reply.json(404, ["error": "not_found", "message": "Not found."])
        }
        let params = req.body.isEmpty ? Frame() : (try? JSONSerialization.jsonObject(with: req.body)) as? Frame
        guard let params else { return reply.json(400, ["error": "invalid_input", "message": "The body must be a JSON object."]) }
        if method == "agents/step" {
            let role = params["role"] as? String
            let denial = queue.sync { () -> HostError? in
                let s = entry.session
                guard sessions[chatId] === s, s.generation == generation else { return HostError("stale_generation", "Session ended.") }
                let member = s.meta.helper.map { sessions[$0.leadChatId]?.meta.atlas == false } ?? false
                return allowed(s.meta.workspaceId, atlas: role != "human" && role != "agent" && !member)
            }
            if let denial { return reply.json(200, ["allowed": false, "reason": denial.message]) }
        }
        let id = "h" + Session.secret().prefix(24) // Core ids start with a letter or digit; base64url may not
        queue.async { [self] in
            guard channel.state == .online else { return reply.json(503, ["error": "core_unavailable", "message": "Adastrion is unreachable."]) }
            calls[id] = { res in
                if res["ok"] as? Bool == true { reply.json(200, res["result"] ?? NSNull()) }
                else {
                    let e = res["error"] as? Frame ?? [:]
                    let code = e["code"] as? String ?? "internal"
                    reply.json(Self.status[code] ?? 409, ["error": code, "message": e["message"] as? String ?? code])
                }
            }
            channel.send(["type": "rpc.req", "id": id, "method": method, "params": params, "chatId": chatId, "generation": generation])
            queue.asyncAfter(deadline: .now() + 120) { [self] in
                calls.removeValue(forKey: id)?(["ok": false, "error": ["code": "core_timeout", "message": "Adastrion did not answer this call in time."]])
            }
        }
    }

    static let status = ["not_found": 404, "invalid_input": 400, "bad_request": 400, "forbidden": 403, "unauthorized": 401,
                         "rate_limited": 429, "core_timeout": 504, "core_unavailable": 503, "body_too_large": 413]

    /// One model call relayed to Core's device endpoint as it streams.
    private func model(_ req: Loopback.Request, _ reply: Loopback.Reply, chatId: String, generation: Int, retried: Bool = false) {
        Task {
            let token: String
            do { token = try await link.access() } catch {
                return reply.json(503, ["error": ["message": "Adastrion sign-in is unavailable: \(error.localizedDescription)", "type": "core_unavailable", "code": "core_unavailable"]])
            }
            var r = URLRequest(url: await link.url("/api/code/device/v1/chat/completions"))
            r.httpMethod = "POST"
            r.httpBody = req.body
            r.timeoutInterval = 900
            let stream = ((try? JSONSerialization.jsonObject(with: req.body)) as? Frame)?["stream"] as? Bool == true
            for (k, v) in ["Authorization": "Bearer \(token)", "Content-Type": "application/json", "Accept": stream ? "text/event-stream" : "application/json",
                           "X-Adastrion-Chat": chatId, "X-Adastrion-Generation": "\(generation)"] { r.setValue(v, forHTTPHeaderField: k) }
            StreamRelay(request: r, reply: reply) { [weak self] status, body in
                // A rotated token: once more with a fresh one.
                guard let self, status == 401, !retried, String(decoding: body, as: UTF8.self).contains("invalid_device_token") else { return false }
                Task { _ = try? await self.link.refresh(stale: token); self.model(req, reply, chatId: chatId, generation: generation, retried: true) }
                return true
            }.start()
        }
    }
}

/// Relays one HTTP response from Core to the loopback reply as it arrives; error bodies become OpenAI's shape.
final class StreamRelay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let request: URLRequest
    let reply: Loopback.Reply
    let retry: (Int, Data) -> Bool
    var status = 0
    var errorBody = Data()
    var session: URLSession?

    init(request: URLRequest, reply: Loopback.Reply, retry: @escaping (Int, Data) -> Bool) {
        self.request = request; self.reply = reply; self.retry = retry
    }

    func start() {
        session = URLSession(configuration: CoreLink.configuration(), delegate: self, delegateQueue: nil)
        session!.dataTask(with: request).resume()
    }

    /// A model call never follows a redirect (CoreLink's policy).
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as! HTTPURLResponse
        status = http.statusCode
        if status < 400 { reply.head(status, ["Content-Type": http.value(forHTTPHeaderField: "Content-Type") ?? "application/json", "Cache-Control": "no-store"]) }
        completionHandler(.allow)
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if status >= 400 { errorBody.append(data) } else if !reply.write(data) { dataTask.cancel() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { s.finishTasksAndInvalidate(); session = nil }
        if status >= 400 {
            if retry(status, errorBody) { return }
            let e = (try? JSONSerialization.jsonObject(with: errorBody)) as? Frame ?? [:]
            let code = e["error"] as? String ?? "model_unavailable"
            return reply.json(status, ["error": ["message": e["message"] as? String ?? "Adastrion answered \(status).", "type": code, "code": code]])
        }
        if let error, status == 0 {
            return reply.json(502, ["error": ["message": "Adastrion is unreachable: \(error.localizedDescription)", "type": "core_unavailable", "code": "core_unavailable"]])
        }
        reply.close()
    }
}
#endif
