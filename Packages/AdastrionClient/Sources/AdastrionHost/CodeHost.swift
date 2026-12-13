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
        public let controller: String?, lastError: String?
    }
    public struct Status: Equatable {
        public var connection = "Not connected"
        public var online = false
        public var sessions: [SessionStatus] = []
        public var lastError: String?
        public init() {}
    }

    /// Capabilities this host declares: Core sends only what they cover.
    public static let capabilities = ["replication", "control", "controller.apple", "files", "sessions.start", "sessions.start.config", "atlas.delegation"]

    public let queue = DispatchQueue(label: "adastrion.host")
    public let link: CoreLink
    let version: String
    var channel: Channel!
    var gateway: Loopback!
    var sessions: [String: Session] = [:]
    var byKey: [String: (session: Session, kind: String)] = [:]
    var calls: [String: (Frame) -> Void] = [:]
    var commandChunks: [String: [Frame]] = [:]
    var folders: [HostState.Folder] = []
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
        self.link = link
        self.version = version
        folders = state.folders
        channel = Channel(queue: queue, link: link, version: version, capabilities: Self.capabilities)
        gateway = try Loopback { [weak self] req, reply in self?.gate(req, reply) }
        channel.onFrame = { [weak self] in self?.handle($0) }
        channel.onState = { [weak self] state in
            guard let self else { return }
            if state != .online { sessions.values.forEach { $0.disconnected() }; commandChunks = [:] }
            // a grant turned off in an app while this computer was away counts from now
            else { Task { try? await self.sync() } }
            if case .stopped(let reason) = state { lastError = reason }
            changed()
        }
        // signed out on Adastrion: no run of this computer's outlives it
        channel.onRevoked = { [weak self] in self?.sessions.values.forEach { $0.stop([:], by: "host") } }
        channel.sessions = { [weak self] in self?.sessions.values.map(\.hello) ?? [] }
        queue.sync { restore(server: state.server, deviceId: state.deviceId) }
    }

    /// Sessions of an earlier run for this sign-in (server and device): listed in the hello so Core keeps them, resumed
    /// in Pi on their next prompt. Another sign-in's stay on disk, unseen.
    private func restore(server: String, deviceId: String) {
        let root = HostPaths.home.appendingPathComponent("sessions")
        for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let meta = try? JSONDecoder().decode(Session.Meta.self, from: data), Wire.validId(meta.chatId),
                  meta.server == server, meta.deviceId == deviceId, dir.lastPathComponent == meta.chatId,
                  let s = try? Session(host: self, meta: meta) else { continue }
            sessions[meta.chatId] = s
        }
    }

    public func start() { queue.async { self.channel.start() } }
    public func stop() { queue.async { self.channel.stop() } }

    public var status: Status { queue.sync { snapshot() } }

    func snapshot() -> Status {
        var s = Status()
        switch channel.state {
        case .online: s.connection = "Online"; s.online = true
        case .connecting: s.connection = "Connecting…"
        case .offline(let why): s.connection = why
        case .stopped(let why): s.connection = why
        }
        s.lastError = lastError
        s.sessions = sessions.values.sorted { $0.meta.startedAt > $1.meta.startedAt }.map {
            SessionStatus(id: $0.chatId, folder: folder($0.meta.workspaceId)?.name ?? "Removed folder", running: $0.running, ready: $0.ready,
                          questions: $0.questions.count, generation: $0.generation,
                          controller: ($0.controller?["controller"] as? Frame)?["kind"] as? String, lastError: $0.lastError)
        }
        return s
    }

    func changed() { onChange(snapshot()) }

    func folder(_ id: String) -> HostState.Folder? { folders.first { $0.id == id } }

    /// Why Core's work may not go into `workspaceId` now (nil: it may): not registered here, App control (for Atlas,
    /// also Atlas delegation) off here, or the folder at its path is not the one registered.
    func allowed(_ workspaceId: String, atlas: Bool = false) -> HostError? {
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
            if let session, let config = f["config"] as? Frame { session.meta.config = try? JSONSerialization.data(withJSONObject: config); try? session.save() }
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
        case "session/start": startSession(f["chatId"] as? String ?? "", params, reply)
        case "files/get", "files/diff", "files/changes":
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
        if p["helper"] != nil { return reply(.failure(HostError("bad_request", "This host does not run Ultra helpers yet."))) }
        let atlas = p["atlas"] as? Bool == true
        let target = "\(workspaceId)/\(mode)/\(base ?? "")/\(atlas)"
        if let pending = starting[chatId] {
            guard pending.target == target else { return reply(.failure(HostError("session_exists", "This chat is being started for another folder."))) }
            starting[chatId]?.replies.append(reply)
            return
        }
        if let s = sessions[chatId] {
            guard s.meta.workspaceId == workspaceId, s.meta.mode == mode else { return reply(.failure(HostError("session_exists", "This chat already has another session on this computer."))) }
            if let e = allowed(workspaceId, atlas: atlas) { return reply(.failure(e)) }
            return reply(.success(result(s)))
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

    /// The saved folders as the queue sees them; the run of a session whose folder lost App control stops.
    private func publish() async {
        let all = await link.state.folders
        queue.sync {
            folders = all
            for s in sessions.values where s.busy && allowed(s.meta.workspaceId) != nil { s.stop([:], by: "host") }
            changed()
        }
    }

    /// Core's registrations and this computer's brought in line, as the companion does: one Core no longer has is
    /// dropped here, a grant stays on here only while Core has it on too, and one off here but on at Core is turned off
    /// there. At every connect and before every start and file call.
    func sync() async throws {
        try await serial { [self] in
            let r = try await link.device("GET", "/api/code/device/workspaces")
            var remote: [String: Frame] = [:]
            for w in r["workspaces"] as? [Frame] ?? [] { if let id = w["id"] as? String { remote[id] = w } }
            for f in await link.state.folders {
                guard let w = remote[f.id] else { continue }
                var patch: Frame = [:]
                if w["appControl"] as? Bool == true, !f.appControl { patch["appControl"] = false }
                if w["atlasDelegation"] as? Bool == true, !f.atlasDelegation { patch["atlasDelegation"] = false }
                if !patch.isEmpty { _ = try? await link.device("PATCH", "/api/code/device/workspaces/\(f.id)", body: patch) }
            }
            try await link.update { state in
                state.folders = state.folders.compactMap { f in
                    guard let w = remote[f.id] else { return nil }
                    var f = f
                    f.appControl = f.appControl && w["appControl"] as? Bool == true
                    f.atlasDelegation = f.atlasDelegation && w["atlasDelegation"] as? Bool == true
                    return f
                }
            }
            await publish()
        }
    }

    /// Registers a folder with Core and keeps it here with its identity; `bookmark` is the Mac's security-scoped one.
    /// Both grants are off unless this computer already held them for this same folder and Core still has them.
    public func addFolder(_ url: URL, bookmark: Data? = nil) async throws -> HostState.Folder {
        try await serial { [self] in
            guard let path = Folders.realPath(url.path), let identity = Folders.identity(path) else { throw HostError("not_a_folder", "Choose a folder.") }
            var body: Frame = ["displayPath": path, "canonicalId": identity, "name": String(URL(fileURLWithPath: path).lastPathComponent.prefix(80))]
            if let root = Git.root(path) { body["gitRoot"] = root }
            let r = try await link.device("POST", "/api/code/device/workspaces", body: body)
            guard let w = r["workspace"] as? Frame, let id = w["id"] as? String else { throw HostError("bad_response", "Core sent no folder.") }
            let had = await link.state.folders.first { $0.id == id && $0.path == path && $0.canonicalId == identity }
            var folder = HostState.Folder(id: id, path: path, name: w["name"] as? String ?? body["name"] as! String)
            folder.bookmark = bookmark ?? had?.bookmark
            folder.canonicalId = identity
            folder.appControl = had?.appControl == true && w["appControl"] as? Bool == true
            folder.atlasDelegation = had?.atlasDelegation == true && w["atlasDelegation"] as? Bool == true
            try await link.update { state in
                state.folders.removeAll { $0.id == id }
                state.folders.append(folder)
            }
            await publish()
            return folder
        }
    }

    /// Turns App control or Atlas delegation on or off. Call only after the person at this computer confirmed it:
    /// Core takes a grant turned on only from the device itself. A grant goes off here before Core is asked; Core's
    /// answer never turns on here what this computer has not (a flag not asked for keeps its value here).
    public func setGrants(_ id: String, appControl: Bool? = nil, atlasDelegation: Bool? = nil) async throws {
        try await serial { [self] in
            guard let folder = await link.state.folders.first(where: { $0.id == id }) else { throw HostError("not_found", "Unknown folder.") }
            if appControl == true || atlasDelegation == true { try Folders.verify(folder.path, id: folder.canonicalId) }
            var body: Frame = [:]
            if let appControl { body["appControl"] = appControl }
            if let atlasDelegation { body["atlasDelegation"] = atlasDelegation }
            try await change(id) { f in
                if appControl == false { f.appControl = false }
                if atlasDelegation == false { f.atlasDelegation = false }
            }
            let r = try await link.device("PATCH", "/api/code/device/workspaces/\(id)", body: body)
            let w = r["workspace"] as? Frame ?? [:]
            try await change(id) { f in
                f.appControl = w["appControl"] as? Bool == true && (appControl ?? f.appControl)
                f.atlasDelegation = w["atlasDelegation"] as? Bool == true && (atlasDelegation ?? f.atlasDelegation)
            }
        }
    }

    private func change(_ id: String, _ edit: @escaping (inout HostState.Folder) -> Void) async throws {
        try await link.update { state in if let i = state.folders.firstIndex(where: { $0.id == id }) { edit(&state.folders[i]) } }
        await publish()
    }

    /// Stops the folder's sessions, removes its registration on Core and forgets it here. It stops counting here first,
    /// so a start still in progress makes nothing.
    public func forget(_ id: String) async throws {
        try await serial { [self] in
            queue.sync {
                folders.removeAll { $0.id == id }
                sessions.values.filter { $0.meta.workspaceId == id }.forEach { $0.stop([:], by: "host"); $0.close() }
            }
            do { _ = try await link.device("DELETE", "/api/code/device/workspaces/\(id)") }
            catch let e as HostError where e.status == 404 {}
            catch { await publish(); throw error }
            try await link.update { $0.folders.removeAll { $0.id == id } }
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
