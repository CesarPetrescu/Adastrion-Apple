// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
import CoreFoundation

/// One Code session on this computer: its Pi process, the journal of events Core relays to clients (generation 0 for
/// the host's own facts before the first engine, then one generation per Pi start, seq from 1), Core's prompts and their
/// receipts, open questions, stops and the replication of Pi's session file (the history clients read). Runs on the
/// host's queue.
final class Session {
    /// meta.json's format: a newer one (or one this version cannot decode) is set aside, never guessed at.
    static let format = 1
    struct Helper: Codable, Equatable {
        let leadChatId: String
        let kind: String
        var arguments: [String] {
            kind == "work" ? ["--exclude-tools", "computer_use"] : ["--tools", "read,grep,find,ls"]
        }
    }
    var tree: String { meta.helper?.leadChatId ?? chatId }
    struct Meta: Codable {
        /// nil in files of the first version, which this one reads as 1.
        var format: Int? = Session.format
        var chatId: String
        var workspaceId: String
        var cwd: String
        /// The session folder's identity at start: Pi starts and files are read only while `cwd` is still that folder.
        var cwdId: String?
        var mode = "direct"
        var worktree: Worktree?
        /// Started for an Atlas task: only such a session takes Atlas's answers.
        var atlas = false
        var helper: Helper?
        var edits: EditHistory?
        /// The sign-in the session belongs to: another server or device never lists or resumes it.
        var server: String
        var deviceId: String
        var generation = 0
        var startTree: String?
        var startedAt = Date()
        var replica = Replica()
        var config: Data?
        /// Core's prompts this session admitted, newest last (the last `keptCommands`; the hello lists the newest
        /// `helloCommands`): saved (and flushed) before the receipt and again before Pi gets one, so a restart never
        /// gives Pi a prompt twice, and a prompt sent again gets the same outcome.
        var commands: [Command] = []
    }
    struct Replica: Codable, Equatable { var generation = 0, offset = 0, sha256 = sha256Hex(Data()) }
    struct Worktree: Codable, Equatable { var path: String, branch: String, base: String }
    struct Command: Codable, Equatable {
        var id: String
        var givenToPi = false
        var marker = false
        /// delivered, failed or stopped; nil while Pi has not answered.
        var outcome: String?
        /// The engine generation it was given to.
        var generation: Int?
        /// Why it failed (the prompt_failed code).
        var code: String?
    }
    static let helloCommands = 64, keptCommands = 512
    /// Core's codes it sends a prompt again for: a failure after admission is replayed as one it never retries.
    static let retryable: Set<String> = ["device_offline", "device_updating", "update_pending", "workspace_unavailable", "workspace_busy",
                                         "computer_busy", "stale_generation", "controller_held", "credentials_unavailable"]

    /// Strong: a session finishing its cleanup keeps its host alive (CodeHost.shutdown drops them).
    let host: CodeHost
    var meta: Meta
    let dir: URL
    var chatId: String { meta.chatId }
    var generation: Int { meta.generation }
    var config: [String: Any] { meta.config.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }

    private var seq: [Int: Int] = [:]
    private var journal: [(g: Int, s: Int, event: Frame)] = []
    /// Core's cursor after its session.resume on this connection; nothing is relayed before it.
    private var cursor: (g: Int, s: Int)?
    private var replicating = false
    private var process: Process?
    /// The running engine: its number (callbacks of an earlier one change nothing) and its processes' marker.
    private var engine = 0
    private var marker = ""
    /// Bumped by a stop, close and shutdown: a launch that was waiting for Node, Pi or the extension does not happen.
    private var launchToken = 0
    /// An exited engine's tree is being swept: nothing launches before, and these wait for its result.
    private var cleaning = false
    private var afterExit: [(Bool, Int) -> Void] = []
    /// The markers of ended engines whose trees no complete look found empty: looked at again by an idle stop and by
    /// shutdown rather than assumed gone.
    var unresolved: Set<String> = []
    /// Core's cursor has been taken once by this run of the host (its numbering starts over at a restart).
    private var resumed = false
    private var input: PiInput?
    private var buffer = Data()
    private var stderrTail = Data()
    private var rpcNext = 0
    private var waiting: [String: (Frame) -> Void] = [:]
    private(set) var ready = false
    private var starting = false
    /// Admitted, not given to Pi yet.
    private var prompts: [(id: String, payload: Frame, atlas: Bool)] = []
    /// The prompt written to Pi that Pi has not answered yet (its preflight), and who waits for that answer.
    private var inFlight: String?
    private var answered: [() -> Void] = []
    /// Admitted by an earlier run of the host and never answered: Pi may have had it, so it is never given again.
    private var lost: Set<String>
    private(set) var running = false
    private(set) var questions: [String: (record: Frame, generation: Int)] = [:]
    /// How each question ended (the first answer wins; the same request again gets the same outcome).
    private var resolved: [String: (key: String, outcome: String, by: String, response: Frame?)] = [:]
    private var resolvedOrder: [String] = []
    private var stops: [(frame: Frame, key: String, by: String)] = []
    var keys = (model: "", internal: "")
    var controller: Frame?
    var lastError: String?
    /// How long a stop waits for Pi's answer to its prompt and to the abort (the companion's ABORT_MS).
    static var abortTimeout: TimeInterval = 30

    /// `fresh`: a new session, saved now; a restored one is only read.
    init(host: CodeHost, meta: Meta, fresh: Bool = true) throws {
        self.host = host
        self.meta = meta
        lost = Set(meta.commands.filter { $0.outcome == nil }.map(\.id))
        dir = try HostPaths.directory(HostPaths.home.appendingPathComponent("sessions/\(meta.chatId)"))
        if fresh { try save() }
    }

    func save() throws { try HostPaths.write(try JSONEncoder().encode(meta), to: dir.appendingPathComponent("meta.json")) }

    var sessionFile: URL { dir.appendingPathComponent("session.jsonl") }
    /// Something runs or waits to: a stop has work to do.
    var busy: Bool { running || inFlight != nil || !prompts.isEmpty || starting }

    // MARK: journal and relay

    /// Journals an event at `g` (default: the current engine's generation) and relays it when Core is following.
    func note(_ event: Frame, at g: Int? = nil) {
        let g = g ?? generation
        let s = (seq[g] ?? 0) + 1
        seq[g] = s
        journal.append((g, s, event))
        if journal.count > 20_000 { journal.removeFirst(journal.count - 20_000) } // ponytail: bounded memory; a resume past it gets a gap
        if let cursor, (g, s) > cursor { relay(g, s, event) }
    }

    private func relay(_ g: Int, _ s: Int, _ event: Frame) {
        host.channel.send(["type": "session.event", "chatId": chatId, "generation": g, "seq": s, "event": Session.slim(event)])
    }

    /// Core follows this session from `cursor` (session.resume) and holds `replica` of its history.
    func resume(cursor c: (g: Int, s: Int), replica: Replica) {
        // this run numbered from 0 again: what it journaled goes after what Core already has, never under it
        if !resumed {
            resumed = true
            if c.s > 0 {
                journal = journal.map { $0.g == c.g ? ($0.g, $0.s + c.s, $0.event) : $0 }
                seq[c.g] = (seq[c.g] ?? 0) + c.s
            }
        }
        let reconnect = resumedOnce
        resumedOnce = true
        cursor = c
        meta.replica = replica
        replicating = false
        let replay = journal.filter { ($0.g, $0.s) > c }
        for e in replay { relay(e.g, e.s, e.event) }
        if reconnect {
            let repeated = Set(replay.compactMap { $0.event["id"] as? String })
            for (id, q) in questions where q.generation == generation && !repeated.contains(id) {
                note(q.record)
            }
        }
        replicate()
    }

    private var resumedOnce = false
    func disconnected() { cursor = nil; replicating = false }

    /// What the hello says about this session.
    var hello: Frame {
        let commands: [Frame] = meta.commands.suffix(Self.helloCommands).map { c in
            var e: Frame = ["id": c.id, "journaled": true, "givenToPi": c.givenToPi || lost.contains(c.id) || c.outcome != nil, "marker": c.marker]
            if c.id == inFlight { e["pending"] = true }
            if c.outcome == "delivered", let g = c.generation { e["generation"] = g }
            return e
        }
        var h: Frame = ["chatId": chatId, "generation": generation, "running": running, "phase": running ? "running" : "idle",
                        "openTools": [String](), "queue": prompts.map { $0.id },
                        "questions": Array(questions.keys.prefix(256)), "lastSeq": seq[generation] ?? 0,
                        "replica": ["offset": meta.replica.offset, "sha256": meta.replica.sha256],
                        "commands": commands, "folder": ["workspaceId": meta.workspaceId, "mode": meta.mode, "held": running]]
        h["coreSettings"] = coreSettings
        return h
    }

    /// Core's event filter keeps only what clients rebuild from; message_update's whole partial message is dropped
    /// here as Core drops it, and an event still over the frame budget becomes a marker of its type.
    static func slim(_ event: Frame) -> Frame {
        var e = event
        if e["type"] as? String == "message_update" {
            e["message"] = nil
            if var ame = e["assistantMessageEvent"] as? Frame { ame["partial"] = nil; e["assistantMessageEvent"] = ame }
        }
        if e["type"] as? String == "agent_end" { e["messages"] = nil }
        if e["type"] as? String == "turn_end" { e = ["type": "turn_end"] }
        let size = (try? JSONSerialization.data(withJSONObject: e).count) ?? 0
        if size > Wire.maxFrameBytes - 1024 { return ["type": e["type"] ?? "unknown", "truncated": true, "bytes": size] }
        return e
    }

    // MARK: replication of Pi's session file

    /// Sends Pi's new complete lines (or the whole file when the replica is of another generation or differs), one
    /// body at a time; replicate.ack continues.
    func replicate() {
        guard cursor != nil, !replicating, host.channel.agreed.contains("replication"),
              let data = try? Data(contentsOf: sessionFile, options: .mappedIfSafe),
              let end = data.lastIndex(of: 0x0a).map({ $0 + 1 }) else { return }
        let r = meta.replica
        let g = max(generation, r.generation)
        let appendable = g == r.generation && r.offset <= end && sha256Hex(data.prefix(r.offset)) == r.sha256
        if appendable && r.offset == end { return }
        let body = appendable ? data.subdata(in: r.offset..<end) : data.prefix(end)
        let head: Frame = appendable
            ? ["type": "replicate", "chatId": chatId, "generation": g, "mode": "append", "offset": r.offset, "prefixSha256": r.sha256]
            : ["type": "replicate", "chatId": chatId, "generation": g, "mode": "snapshot", "offset": end, "prefixSha256": sha256Hex(data.prefix(end))]
        replicating = true
        for f in Wire.chunks(body, head: head) { host.channel.send(f) }
    }

    func replicated(_ ack: Frame) {
        replicating = false
        let next = Replica(generation: ack["generation"] as? Int ?? 0, offset: ack["offset"] as? Int ?? 0, sha256: ack["sha256"] as? String ?? "")
        let progressed = next != meta.replica
        meta.replica = next
        try? save()
        if progressed { replicate() }
    }

    var coreSettings: Frame {
        ["model": config["model"] as? String ?? "SmartModel", "thinking": config["thinking"] as? String ?? "off",
         "ultra": config["ultra"] as? Bool == true]
    }

    private var changing = false
    func settings(_ p: Frame, _ done: @escaping (Result<Frame,HostError>) -> Void) {
        let levels = ["off","minimal","low","medium","high","xhigh","max"]
        guard p["model"] == nil || (p["model"] as? String)?.range(of: #"^[A-Za-z0-9._:/-]{1,128}$"#, options: .regularExpression) != nil,
              p["thinking"] == nil || levels.contains(p["thinking"] as? String ?? ""),
              p["ultra"] == nil || Self.boolean(p["ultra"]) != nil else {
            return done(.failure(HostError("bad_request", "Invalid model, thinking level or Ultra setting.")))
        }
        guard !changing, !starting else { return done(.failure(HostError("workspace_busy", "Pi is changing configuration."))) }
        changing = true
        let originalEngine = engine
        var changes = p.filter { ["model","thinking","ultra"].contains($0.key) }
        var commands: [Frame] = []
        if ready {
            if let m = p["model"] { commands.append(["type":"set_model", "provider":"adastrion", "modelId":m]) }
            if let t = p["thinking"] { commands.append(["type":"set_thinking_level","level":t]) }
            if !commands.isEmpty { commands.append(["type":"get_state"]) }
        }
        func apply() {
            if !commands.isEmpty {
                let cmd = commands.removeFirst()
                call(cmd, timeout: 15) { [self] answer in
                    guard engine == originalEngine, answer["success"] as? Bool == true else {
                        changing = false
                        return done(.failure(HostError("engine_error", "Pi could not apply the requested settings.")))
                    }
                    if cmd["type"] as? String == "get_state", let state = answer["data"] as? Frame {
                        if let level = state["thinkingLevel"] as? String, levels.contains(level) { changes["thinking"] = level }
                        if let model = (state["model"] as? Frame)?["id"] as? String { changes["model"] = model }
                    }
                    apply()
                }
                return
            }
            changing = false
            let old = meta.config
            do {
                meta.config = try JSONSerialization.data(withJSONObject: config.merging(changes) { $1 })
                try save()
                note(coreSettings.merging(["type":"settings_changed","by":"core"]) { $1 })
                done(.success(coreSettings))
            } catch {
                meta.config = old
                done(.failure(HostError("state_unwritable", "Could not save session settings.")))
            }
        }
        apply()
    }

    // MARK: Core's prompts

    private func record(_ id: String, _ change: (inout Command) -> Void) {
        if let i = meta.commands.firstIndex(where: { $0.id == id }) { change(&meta.commands[i]) }
    }

    private func receipt(_ id: String, given: Bool) {
        host.channel.send(["type": "receipt", "chatId": chatId, "generation": generation, "commandId": id, "givenToPi": given])
    }

    /// A Core prompt: refused, or recorded on disk before its receipt and given to Pi in turn. A prompt sent again gets
    /// its receipt again and is never given twice.
    static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    var atlasControl: Bool { (controller?["controller"] as? Frame)?["kind"] as? String == "atlas" }
    private(set) var atlasTurn = false

    func command(_ f: Frame, payload: Frame) {
        let id = f["commandId"] as? String ?? ""
        // sent again: its receipt again, never given twice; one that ended without Pi ends the same way, for good
        if let known = meta.commands.first(where: { $0.id == id }) {
            receipt(id, given: known.givenToPi || lost.contains(id) || known.outcome != nil)
            if lost.contains(id), known.outcome == nil {
                fail(id, code: "prompt_lost", message: "The host restarted before Pi answered this prompt. Review the transcript before sending it again.")
                try? save()
            } else if let outcome = known.outcome, outcome != "delivered" {
                let code = known.code.map { Self.retryable.contains($0) ? "prompt_refused" : $0 } ?? (outcome == "stopped" ? "stopped" : "prompt_refused")
                note(["type": "prompt_failed", "requestKey": "core:\(id)", "commandId": id, "code": code,
                      "message": "This prompt already ended on this computer without running. Send it again as a new prompt."])
            }
            return
        }
        guard let message = payload["message"] as? String else { return host.refuse(id, "bad_frame", "A prompt needs its message.") }
        let atlas = Self.boolean(payload["atlas"]) == true
        if payload["atlas"] != nil && Self.boolean(payload["atlas"]) == nil {
            return host.refuse(id, "bad_frame", "Expected an Atlas flag.")
        }
        if let reach = payload["reach"] {
            guard atlas, let post = (reach as? Frame)?["postId"] as? String, !post.isEmpty else {
                return host.refuse(id, "bad_frame", "Reach requires an Atlas post.")
            }
        }
        if atlasControl && !atlas { return host.refuse(id, "controller_held", "Take control of this session before sending.") }
        if atlas && payload["recover"] != nil && !meta.atlas {
            return host.refuse(id, "forbidden", "Only you can confirm recovery in your own session.")
        }
        if let e = refusal(atlas: atlas) { return host.refuse(id, e.code, e.message) }
        // one made for another engine is not admitted into this one: Core sends it again at the generation it learns
        guard f["generation"] as? Int == generation else { return host.refuse(id, "stale_generation", "The session is at generation \(generation).") }
        guard host.claim(self, command: id) else { return }
        // trimmed only once the admission is saved
        let before = meta.commands
        meta.commands.append(Command(id: id))
        if meta.commands.count > Self.keptCommands { meta.commands.removeFirst(meta.commands.count - Self.keptCommands) }
        do { try save() } catch {
            meta.commands = before
            return host.refuse(id, "journal_unavailable", "This computer could not record the prompt: \(error.localizedDescription)")
        }
        let text = message.replacingOccurrences(of: #"^\[Core command [0-9a-f-]{36} [0-9a-f-]{36}\]\n"#, with: "", options: .regularExpression)
        note(["type": "prompt_admitted", "requestKey": "core:\(id)", "commandId": id, "by": "core", "text": String(text.prefix(4000)), "core": true])
        prompts.append((id, payload, atlas))
        receipt(id, given: false)
        deliver()
        host.changed() // busy now: Stop has work to do
    }

    /// Ends `id` without Pi: recorded and journaled as failed (`stopped` for a stop's).
    private func fail(_ id: String, code: String, message: String) {
        record(id) { $0.outcome = code == "stopped" ? "stopped" : "failed"; $0.code = code }
        // admitted already: never one of the codes Core sends a prompt again for
        note(["type": "prompt_failed", "requestKey": "core:\(id)", "commandId": id, "code": Self.retryable.contains(code) ? "prompt_refused" : code,
              "message": String(message.prefix(2000))])
    }

    private func failQueued(code: String, message: String) {
        guard !prompts.isEmpty else { return }
        for p in prompts { fail(p.id, code: code, message: message) }
        prompts = []
        try? save()
    }

    /// Why this session may not work now (its folder's grants or identity, or its own folder's), else nil.
    private func refusal(atlas: Bool = false) -> HostError? {
        if let helper = meta.helper {
            guard let lead = host.sessions[helper.leadChatId], lead.meta.helper == nil, !lead.meta.atlas,
                  lead.meta.workspaceId == meta.workspaceId, lead.meta.cwdId == meta.cwdId, lead.meta.mode == "direct" else {
                return HostError("forbidden", "The helper no longer has a lead in this folder.")
            }
        }
        if let e = host.allowed(meta.workspaceId, atlas: atlas) { return e }
        do { try Folders.verify(meta.cwd, id: meta.cwdId) } catch { return error as? HostError }
        return nil
    }

    private func deliver() {
        // a prompt that came during a stop waits for it: the stop's abort is not for its run
        guard inFlight == nil, stops.isEmpty, let next = prompts.first else { return }
        // the grants as they are now, not as they were at admission
        if let e = refusal(atlas: next.atlas) { return failQueued(code: e.code, message: e.message) }
        guard ready else { return startEngine() }
        prompts.removeFirst()
        let id = next.id
        let g = generation // read before record's exclusive access to meta
        record(id) { $0.givenToPi = true; $0.generation = g }
        do { try save() } catch {
            fail(id, code: "journal_unavailable", message: "This computer could not record the prompt: \(error.localizedDescription)")
            return deliver()
        }
        inFlight = id
        atlasTurn = atlasTurn || next.atlas
        receipt(id, given: true)
        var rpc: Frame = ["type": "prompt", "message": next.payload["message"] as! String,
                          "streamingBehavior": next.payload["streamingBehavior"] as? String ?? "followUp"]
        if let images = next.payload["images"] { rpc["images"] = images }
        call(rpc, timeout: 1800) { [self] r in
            inFlight = nil
            if !running && r["success"] as? Bool != true { atlasTurn = false }
            let key = "core:\(id)"
            if r["success"] as? Bool == true {
                record(id) { $0.outcome = "delivered" }
                note(["type": "prompt_delivered", "requestKey": key, "commandId": id,
                      "disposition": (r["data"] as? Frame)?["disposition"] as? String ?? "started"])
            } else {
                record(id) { $0.outcome = "failed"; $0.code = "engine_error" }
                note(["type": "prompt_failed", "requestKey": key, "commandId": id, "code": "engine_error",
                      "message": String((r["error"] as? String ?? "Pi refused the prompt.").prefix(2000))])
            }
            try? save()
            let waiting = answered
            answered = []
            waiting.forEach { $0() }
            deliver()
            host.changed() // idle again when Pi refused it and nothing else runs: Stop has nothing left to do
        }
    }

    // MARK: Pi

    private func startEngine() {
        guard !starting, !cleaning, process == nil else { return }
        starting = true
        let token = launchToken
        Task {
            do {
                let runtime = try await host.runtime()
                let ext = try await host.extensionPath()
                // the grants as Core has them after the wait for Node, Pi or the extension, not as they were before it
                try await host.sync()
                host.queue.async { [self] in
                    // stopped, closed, revoked, forgotten or replaced while Node, Pi or the extension came: nothing starts
                    guard token == launchToken else { return }
                    if let e = refusal(atlas: prompts.contains { $0.atlas }) { starting = false; return failQueued(code: e.code, message: e.message) }
                    launch(runtime, ext)
                }
            } catch {
                host.queue.async { if token == self.launchToken { self.failStart(error.localizedDescription) } }
            }
        }
    }

    private func failStart(_ message: String) {
        starting = false
        lastError = message
        failQueued(code: "engine_failed", message: message)
        host.changed()
    }

    private func launch(_ runtime: PiRuntime, _ ext: URL) {
        meta.generation = max(meta.generation, journal.last?.g ?? 0) + 1
        try? save()
        keys = (model: "acm_" + Self.secret(), internal: "aci_" + Self.secret())
        engine += 1
        marker = UUID().uuidString.lowercased()
        let e = engine, mark = marker
        do {
            let agent = try HostPaths.directory(dir.appendingPathComponent("pi"))
            try writeAgent(agent)
            let p = Process()
            p.executableURL = runtime.node
            let c = config
            p.arguments = [runtime.entry.path, "--session", sessionFile.path, "--model", "adastrion/\(c["model"] as? String ?? "SmartModel")",
                           "--thinking", c["thinking"] as? String ?? "off", "--no-approve", "--no-extensions", "-e", ext.path]
            if let helper = meta.helper { p.arguments = (p.arguments ?? []) + helper.arguments }
            p.currentDirectoryURL = URL(fileURLWithPath: meta.cwd)
            p.environment = environment(agent)
            let stdin = Pipe(), output = Pipe(), errors = Pipe()
            p.standardInput = stdin; p.standardOutput = output; p.standardError = errors
            output.fileHandleForReading.readabilityHandler = { [weak self] h in
                let data = h.availableData
                guard let self else { return }
                self.host.queue.async { if self.engine == e { self.read(data) } }
            }
            stderrTail = Data()
            errors.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                guard let self else { return }
                self.host.queue.async {
                    guard self.engine == e else { return }
                    self.stderrTail.append(d)
                    if self.stderrTail.count > 8192 { self.stderrTail = self.stderrTail.suffix(4096) }
                }
            }
            let g = generation
            p.terminationHandler = { [weak self] proc in
                output.fileHandleForReading.readabilityHandler = nil
                self?.host.queue.async { self?.exited(proc, generation: g, marker: mark) }
            }
            buffer = Data()
            try p.run()
            process = p
            input = PiInput(stdin.fileHandleForWriting)
            host.register(self)
            note(["type": "engine_started", "pid": Int(p.processIdentifier), "containment": "none"])
            handshake(ext, engine: e)
        } catch {
            failStart("Pi could not start: \(error.localizedDescription)")
        }
    }

    private func environment(_ agent: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { k, _ in
            !["ADASTRION_", "ACODE_", "PI_"].contains { k.uppercased().hasPrefix($0) }
        }
        #if os(macOS)
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        #endif
        let noProxy = [env["NO_PROXY"] ?? env["no_proxy"], "127.0.0.1,localhost,::1"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ",")
        env["NO_PROXY"] = noProxy; env["no_proxy"] = noProxy
        env["PI_OFFLINE"] = "1"; env["PI_TELEMETRY"] = "0"; env["PI_SKIP_VERSION_CHECK"] = "1"
        env["PI_CODING_AGENT_DIR"] = agent.path
        env["ADASTRION_API_URL"] = "http://127.0.0.1:\(host.gateway.port)"
        env["ADASTRION_HOLD_MS"] = "600000"
        env[Sweep.variable] = marker
        return env
    }

    /// models.json and settings.json for the `adastrion` provider behind this host's loopback gateway.
    private func writeAgent(_ agent: URL) throws {
        let c = config
        let model = c["model"] as? String ?? "SmartModel"
        var models = (c["models"] as? [Frame] ?? []).filter { $0["baseUrl"] == nil && $0["apiKey"] == nil && $0["headers"] == nil && $0["id"] is String }
        if !models.contains(where: { $0["id"] as? String == model }) {
            models.append(["id": model, "name": model, "reasoning": false, "input": ["text"], "contextWindow": 131072, "maxTokens": 8192])
        }
        models = models.map { $0.merging(["cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0]]) { $1 } }
        let provider: Frame = ["baseUrl": "http://127.0.0.1:\(host.gateway.port)/v1", "api": "openai-completions", "apiKey": keys.model,
            "compat": ["supportsDeveloperRole": false, "supportsReasoningEffort": false, "supportsStore": false, "maxTokensField": "max_tokens", "supportsStrictMode": false],
            "models": models]
        let maxTokens = models.first { $0["id"] as? String == model }?["maxTokens"] as? Int ?? 8192
        let settings: Frame = ["defaultProvider": "adastrion", "defaultModel": model, "defaultTools": ["+ls"],
            "compaction": ["enabled": true, "reserveTokens": 32768, "keepRecentTokens": 20000,
                           "modelOverrides": ["adastrion/\(model)": ["reserveTokens": max(32768, maxTokens + 4096)]]],
            "enableInstallTelemetry": false, "defaultProjectTrust": "never", "cacheWarming": "off", "httpIdleTimeoutMs": 900000,
            "retry": ["enabled": true, "maxRetries": 180, "baseDelayMs": 2000, "maxAgentDelayMs": 3600000]]
        for (name, value) in [("models.json", ["providers": ["adastrion": provider]] as Frame), ("settings.json", settings)] {
            let url = agent.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: try JSONSerialization.data(withJSONObject: value), attributes: [.posixPermissions: 0o600])
        }
        let append = agent.appendingPathComponent("APPEND_SYSTEM.md")
        if let text = c["appendSystem"] as? String, !text.isEmpty { try text.write(to: append, atomically: true, encoding: .utf8) }
        else { try? FileManager.default.removeItem(at: append) }
    }

    /// The extension's own command must be there, then it takes the internal key, then Pi says its session id.
    private func handshake(_ ext: URL, engine e: Int) {
        call(["type": "get_commands"], timeout: 30) { [self] r in
            guard engine == e else { return }
            let commands = ((r["data"] as? Frame)?["commands"] as? [Frame]) ?? []
            guard commands.filter({ $0["name"] as? String == "adastrion-auth" }).count == 1 else {
                return engineFailed("The Adastrion Pi extension did not load.")
            }
            call(["type": "prompt", "message": "/adastrion-auth \(keys.internal)"], timeout: 630) { [self] r in
                guard engine == e else { return }
                guard r["success"] as? Bool == true, (r["data"] as? Frame)?["disposition"] as? String == "handled" else {
                    return engineFailed("The Adastrion Pi extension refused its key: \(r["error"] as? String ?? "no answer")")
                }
                call(["type": "get_state"], timeout: 30) { [self] r in
                    guard engine == e, process != nil else { return }
                    let state = r["data"] as? Frame ?? [:]
                    note(["type": "engine_ready", "nativeSessionId": state["sessionId"] as? String ?? "", "harnessVersion": PiRuntime.piVersion])
                    ready = true
                    starting = false
                    host.changed()
                    deliver()
                }
            }
        }
    }

    private func engineFailed(_ message: String) {
        lastError = message
        if let process { end(process) }
    }

    /// SIGTERM, then SIGKILL if Pi is still there 3 s later.
    private func end(_ p: Process) {
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(pid, SIGKILL) } }
    }

    private func exited(_ p: Process, generation g: Int, marker mark: String) {
        guard p === process else { return }
        let stderr = String(decoding: stderrTail.suffix(1000), as: UTF8.self)
        process = nil; input = nil; ready = false; starting = false
        cleaning = true
        host.unregister(self)
        let pending = waiting
        waiting = [:]
        for (_, done) in pending { done(["type": "response", "success": false, "error": "Pi exited."]) }
        if running || p.terminationStatus != 0, lastError == nil { lastError = "Pi exited (\(p.terminationStatus)). \(stderr)" }
        running = false
        atlasTurn = false
        for id in Array(questions.keys) { resolve(id, outcome: "expired", by: "host", reason: "engine_exited") }
        let reason = p.terminationReason == .exit ? "exit" : "signal", code = Int(p.terminationStatus)
        // its own tree only (its marker), and no new engine before that is done
        sweep(mark, keep: nil) { [self] empty, killed in
            if !empty { unresolved.insert(mark) }
            note(["type": "engine_exited", "reason": reason, "code": code, "cleanup": "unconfirmed", "empty": empty], at: g)
            cleaning = false
            let waiters = afterExit
            afterExit = []
            waiters.forEach { $0(empty, killed) }
            replicate()
            host.changed()
            deliver()
        }
    }

    /// Kills what is left of the tree of the engine `marker` names (Pi itself kept when `keep` names it), off the
    /// host's queue. `empty` only when a complete look found none.
    private func sweep(_ marker: String, keep: pid_t?, _ done: @escaping (Bool, Int) -> Void) {
        DispatchQueue.global().async { [self] in
            let r = Sweep.sweep(marker, keep: keep)
            host.queue.async { done(r.empty, r.killed) }
        }
    }

    private func call(_ rpc: Frame, timeout: TimeInterval, _ done: @escaping (Frame) -> Void) {
        rpcNext += 1
        let id = "r\(rpcNext)"
        waiting[id] = done
        write(rpc.merging(["id": id]) { $1 })
        host.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            if let done = self?.waiting.removeValue(forKey: id) { done(["type": "response", "id": id, "success": false, "error": "Pi did not answer in time."]) }
        }
    }

    private func write(_ rpc: Frame) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: rpc) else { return }
        data.append(0x0a)
        let id = rpc["id"] as? String
        // dropped unwritten (revoke): a call for it is answered here, Pi never will
        input.write(data) { [weak self] in
            guard let id else { return }
            self?.host.queue.async { self?.waiting.removeValue(forKey: id)?(["type": "response", "id": id, "success": false, "error": "Not given to Pi: this folder's access ended."]) }
        }
    }

    /// This folder's access ended (Off, Forget, Core's Off, sign-out): nothing still queued for Pi reaches it, and a Pi
    /// stuck in the middle of a line is ended.
    func revoke() {
        guard let input, let process else { return }
        if input.drop() { end(process) }
    }

    private func read(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0a) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[(nl + 1)...])
            guard let record = (try? JSONSerialization.jsonObject(with: line)) as? Frame, let type = record["type"] as? String else { continue }
            if type == "response", let id = record["id"] as? String { waiting.removeValue(forKey: id)?(record); continue }
            event(type, record)
        }
    }

    /// The host's own facts never come from Pi.
    static let facts: Set<String> = ["engine_started", "engine_ready", "engine_exited", "prompt_admitted", "prompt_delivered", "prompt_failed",
        "command_received", "question_resolved", "stop_requested", "stop_result", "recovery", "recovery_confirmed", "folder_held",
        "folder_released", "settings_changed", "controller_changed", "boot_resumed"]

    private var writes: [String:(path:String,before:String)] = [:]
    private func writing(_ event:Frame, finished:Bool) {
        guard let id = event["toolCallId"] as? String else { return }
        if finished {
            guard let edit = writes.removeValue(forKey:id), event["isError"] as? Bool != true,
                  let hash = EditHistory.fingerprint(edit.path,cwd:meta.cwd,chat:chatId) else { return }
            if meta.edits == nil { meta.edits = EditHistory() }
            meta.edits?.record(edit.path,before:edit.before,after:hash)
            try? save()
            return
        }
        guard let name = event["toolName"] as? String else { return }
        if ["bash","powershell"].contains(name) {
            if meta.edits == nil { meta.edits = EditHistory() }
            meta.edits?.opaque.insert(name)
        }
        guard ["edit","write"].contains(name), let args = event["args"] as? Frame,
              let path = (args["path"] ?? args["file_path"]) as? String else { return }
        let rel = Folders.below(path,meta.cwd) ?? path
        if let fingerprint = EditHistory.fingerprint(rel,cwd:meta.cwd,chat:chatId) { writes[id] = (rel,fingerprint) }
    }
    private func event(_ type: String, _ record: Frame) {
        if Self.facts.contains(type) { return }
        switch type {
        case "agent_start": running = true; host.changed()
        case "agent_settled": running = false; atlasTurn = false; host.changed()
        case "extension_ui_request":
            if ["select", "input", "confirm", "editor"].contains(record["method"] as? String ?? ""), let id = record["id"] as? String {
                questions[id] = (record, generation)
                host.changed()
            }
        case "tool_execution_start": writing(record,finished:false)
        case "tool_execution_end": writing(record,finished:true)
        case "message_end": watchMarker(record)
        default: break
        }
        note(record)
        if ["message_end", "turn_end", "agent_settled", "tool_execution_end"].contains(type) { replicate() }
    }

    /// A Core prompt's user message reached Pi: once Pi's session file holds its marker, the native receipt goes out.
    private func watchMarker(_ record: Frame) {
        guard let message = record["message"] as? Frame, message["role"] as? String == "user" else { return }
        let text = (message["content"] as? String) ?? ((message["content"] as? [Frame]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard let m = text.range(of: #"^\[Core command [0-9a-f-]{36} [0-9a-f-]{36}\]"#, options: .regularExpression) else { return }
        let parts = text[m].dropFirst(14).dropLast().split(separator: " ").map(String.init)
        guard parts.count == 2, meta.commands.first(where: { $0.id == parts[0] })?.marker == false else { return }
        let needle = Data(text[m].utf8)
        let g = generation
        func look(_ tries: Int) {
            if (try? Data(contentsOf: sessionFile, options: .mappedIfSafe))?.range(of: needle) != nil {
                self.record(parts[0]) { $0.marker = true }
                try? save()
                note(["type": "command_received", "requestKey": "core:\(parts[0])", "commandId": parts[0], "nonce": parts[1]], at: g)
            } else if tries > 0 {
                host.queue.asyncAfter(deadline: .now() + 0.1) { look(tries - 1) }
            }
        }
        look(20)
    }

    // MARK: answers and stops

    private func resolve(_ id: String, outcome: String, by: String, key: String = "", response: Frame? = nil, reason: String? = nil) {
        questions[id] = nil
        var e: Frame = ["type": "question_resolved", "id": id, "outcome": outcome, "by": by]
        if !key.isEmpty { e["requestKey"] = key }
        if let response { e["response"] = response }
        if let reason { e["reason"] = reason }
        note(e)
        resolved[id] = (key, outcome, by, response)
        resolvedOrder.append(id)
        if resolvedOrder.count > 256 { resolved[resolvedOrder.removeFirst()] = nil }
    }

    /// Core's answer: the first one wins; the same request again gets its outcome again. Atlas answers only in a
    /// session started for Atlas, and only while both grants are on here.
    func answer(_ f: Frame) {
        let id = f["questionId"] as? String ?? "", key = f["requestKey"] as? String ?? ""
        let response = f["response"] as? Frame ?? [:]
        let refuse = { (code: String, message: String) in self.host.channel.send(["type": "error", "code": code, "message": message, "ref": key]) }
        if f["atlas"] != nil && Self.boolean(f["atlas"]) == nil { return refuse("bad_frame", "Expected an Atlas flag.") }
        let atlas = Self.boolean(f["atlas"]) == true
        if atlas {
            guard meta.atlas else { return refuse("forbidden", "Atlas never answers this session's questions; they come to you.") }
            if let e = host.allowed(meta.workspaceId, atlas: true) { return refuse(e.code, e.message) }
        }
        var ack: Frame = ["type": "answer.ack", "chatId": chatId, "questionId": id, "requestKey": key]
        if let r = resolved[id] {
            if ["expired", "invalid"].contains(r.outcome) { ack["status"] = "invalid" }
            else {
                ack["status"] = r.key == key ? "accepted" : "already_resolved"
                ack["resolvedBy"] = r.by
                if let previous = r.response { ack["response"] = previous }
            }
            return host.channel.send(ack)
        }
        guard let q = questions[id], ready, f["generation"] as? Int == q.generation else {
            ack["status"] = "invalid"
            return host.channel.send(ack)
        }
        var reply: Frame = ["type": "extension_ui_response", "id": id]
        if response["cancelled"] as? Bool == true { reply["cancelled"] = true }
        else if let confirmed = response["confirmed"] as? Bool { reply["confirmed"] = confirmed }
        else if let value = response["value"] as? String, value.utf8.count <= 65536 { reply["value"] = value }
        else { return refuse("bad_answer", "The answer is malformed.") }
        write(reply)
        let by = atlas ? "atlas" : "core"
        resolve(id, outcome: reply["cancelled"] != nil ? "cancelled" : "answered", by: by, key: key, response: response)
        ack["status"] = "accepted"; ack["resolvedBy"] = by; ack["response"] = response
        host.channel.send(ack)
        host.changed()
    }

    /// Stops the run: prompts not yet given to Pi fail as stopped; a prompt Pi has not answered is waited for (Pi
    /// ignores an abort before it answers); then Pi's queue is cleared, its questions cancelled and its run aborted, and
    /// whatever of the engine's tree is left besides Pi is killed. With no run (Pi still starting, or none) a launch
    /// still to come is cancelled, and a Pi still starting is kept for the next prompt, as the companion keeps it (ending
    /// it would fail a prompt Core sent it meanwhile). Confirmed only when Pi acknowledged the abort (or there was no
    /// run) and a complete look found no process of the engine's tree; the cleanup is always unconfirmed (a process can
    /// drop the marker). Prompts that arrive meanwhile wait for the stop. Concurrent stops share one; one of Core's for
    /// another generation is refused.
    func stop(_ f: Frame, by: String = "core") {
        let key = f["requestKey"] as? String ?? "stop:\(UUID().uuidString.lowercased())"
        if f["type"] != nil, f["generation"] as? Int != generation {
            return host.channel.send(["type": "error", "code": "stale_generation", "message": "The session is at generation \(generation).", "ref": key])
        }
        host.slots.waiting.removeAll { $0.agent.chat == chatId }
        note(["type": "stop_requested", "by": by, "requestKey": key])
        failQueued(code: "stopped", message: "Stopped before it reached Pi.")
        stops.append((f, key, by))
        guard stops.count == 1 else { return }
        let g = generation
        let finish = { [self] (abortAcked: Bool, noRun: Bool, empty: Bool, killed: Int) in
            let confirmed = (abortAcked || noRun) && empty
            for s in stops {
                note(["type": "stop_result", "by": s.by, "requestKey": s.key, "generation": g, "confirmed": confirmed, "cleanup": "unconfirmed",
                      "abortAcked": abortAcked, "killed": killed])
                if s.frame["type"] != nil {
                    host.channel.send(["type": "stop.ack", "chatId": chatId, "generation": g, "requestKey": s.key, "confirmed": confirmed, "cleanup": "unconfirmed"])
                }
            }
            stops = []
            if confirmed { running = false; atlasTurn = false }
            host.changed()
            deliver()
        }
        let halt = { [self] in
            guard ready, let p = process else {
                // Pi still starting (its prompts already failed as stopped) has no run: what it started is killed
                if let p = process { let mark = marker; return sweep(mark, keep: p.processIdentifier) { finish(false, true, $0, $1) } }
                launchToken += 1
                starting = false
                if cleaning { return afterExit.append { finish(false, true, $0, $1) } }
                // trees of ended engines not confirmed empty: looked at again, not assumed
                return recheck(Array(unresolved)) { finish(false, true, $0, $1) }
            }
            let pid = p.processIdentifier, mark = marker
            write(["type": "clear_queue"])
            for (id, q) in questions where q.generation == generation {
                write(["type": "extension_ui_response", "id": id, "cancelled": true])
                resolve(id, outcome: "cancelled", by: by, reason: "stop")
            }
            var acked: Bool?
            call(["type": "abort"], timeout: Self.abortTimeout) { [self] r in
                acked = r["success"] as? Bool == true
                sweep(mark, keep: pid) { finish(acked!, false, $0, $1) }
            }
            // Pi's abort waits for the tools it ends: what it cannot end is killed meanwhile, Pi itself kept
            host.queue.asyncAfter(deadline: .now() + 5) { [self] in if acked == nil { sweep(mark, keep: pid) { _, _ in } } }
        }
        guard inFlight != nil else { return halt() }
        // Pi answers a prompt after its preflight, and an abort before that answer is a no-op: wait for the answer,
        // then stop the run it started; past the wait, report unconfirmed and stop that run when the answer comes
        call(["type": "abort"], timeout: Self.abortTimeout) { _ in }
        var waited = false
        answered.append { if !waited { waited = true; halt() } }
        host.queue.asyncAfter(deadline: .now() + Self.abortTimeout) { [self] in
            guard !waited else { return }
            waited = true
            finish(false, false, false, 0)
            answered.insert({ [self] in write(["type": "clear_queue"]); call(["type": "abort"], timeout: Self.abortTimeout) { _ in } }, at: 0)
        }
    }

    /// Ends the Pi process (forget folder) and any launch still to come.
    func close() {
        launchToken += 1
        if let process { end(process) } else { starting = false }
    }

    /// Ends this session's Pi for good (sign-out, Quit, the command's exit): queued prompts fail, nothing launches any
    /// more, and `done` runs once Pi exited and its tree was swept: whether a complete look found that tree (and any
    /// earlier one left unresolved) empty.
    func shutdown(_ done: @escaping (Bool) -> Void) {
        failQueued(code: "stopped", message: "This computer stopped hosting Code work.")
        close()
        let earlier = Array(unresolved)
        if process != nil || cleaning { afterExit.append { [self] empty, _ in recheck(earlier) { ok, _ in done(empty && ok) } } }
        else { recheck(earlier) { ok, _ in done(ok) } }
    }

    /// Looks again at each of `marks` (trees left unresolved), one after another: whether every one was found empty
    /// (those are forgotten), and how many processes were signalled.
    private func recheck(_ marks: [String], clean: Bool = true, killed: Int = 0, _ done: @escaping (Bool, Int) -> Void) {
        guard let mark = marks.first else { return done(clean, killed) }
        sweep(mark, keep: nil) { [self] empty, k in
            if empty { unresolved.remove(mark) }
            recheck(Array(marks.dropFirst()), clean: clean && empty, killed: killed + k, done)
        }
    }

    static func secret() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL }
}

/// Pi's stdin, written line by line in order off the host's queue: a Pi that stopped reading never holds up the host
/// (when it ends, its pipe closes and a stalled write fails; SIGPIPE is ignored). Lines not written yet can be dropped.
final class PiInput {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "adastrion.host.pi-stdin")
    private let lock = NSLock()
    private var epoch = 0, writing = false

    init(_ handle: FileHandle) { self.handle = handle }

    /// `dropped` runs instead (off the host's queue) when the line is dropped before it was written.
    func write(_ line: Data, dropped: @escaping () -> Void = {}) {
        lock.lock(); let e = epoch; lock.unlock()
        queue.async { [self] in
            lock.lock()
            let current = e == epoch
            if current { writing = true }
            lock.unlock()
            guard current else { return dropped() }
            try? handle.write(contentsOf: line)
            lock.lock(); writing = false; lock.unlock()
        }
    }

    /// Drops every line not written yet; true when one is being written (Pi stopped reading in the middle of it).
    /// ponytail: "being written" stands for "stuck"; a line Pi is still reading normally counts too, and its Pi ends
    func drop() -> Bool {
        lock.lock(); defer { lock.unlock() }
        epoch += 1
        return writing
    }
}
#endif
