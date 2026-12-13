// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation

/// One Code session on this computer: its Pi process, the journal of events Core relays to clients (generation 0 for
/// the host's own facts before the first engine, then one generation per Pi start, seq from 1), Core's prompts and their
/// receipts, open questions, stops and the replication of Pi's session file (the history clients read). Runs on the
/// host's queue.
final class Session {
    struct Meta: Codable {
        var chatId: String
        var workspaceId: String
        var cwd: String
        var generation = 0
        var startTree: String?
        var startedAt = Date()
        var replica = Replica()
        var config: Data?
    }
    struct Replica: Codable, Equatable { var generation = 0, offset = 0, sha256 = sha256Hex(Data()) }

    unowned let host: CodeHost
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
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = Data()
    private var rpcNext = 0
    private var waiting: [String: (Frame) -> Void] = [:]
    private(set) var ready = false
    private var starting = false
    private var prompts: [Frame] = []
    private var delivering = false
    private(set) var running = false
    private(set) var questions: [String: Frame] = [:]
    private var commands: [String: (givenToPi: Bool, marker: Bool)] = [:]
    private var stopping: [Frame] = []
    var keys = (model: "", internal: "")
    var controller: Frame?
    var lastError: String?

    init(host: CodeHost, meta: Meta) throws {
        self.host = host
        self.meta = meta
        dir = try HostPaths.directory(HostPaths.home.appendingPathComponent("sessions/\(meta.chatId)"))
        try save()
    }

    func save() throws {
        try JSONEncoder().encode(meta).write(to: dir.appendingPathComponent("meta.json"), options: .atomic)
    }

    var sessionFile: URL { dir.appendingPathComponent("session.jsonl") }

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
        cursor = c
        meta.replica = replica
        replicating = false
        for e in journal where (e.g, e.s) > c { relay(e.g, e.s, e.event) }
        replicate()
    }

    func disconnected() { cursor = nil; replicating = false }

    /// What the hello says about this session.
    var hello: Frame {
        var h: Frame = ["chatId": chatId, "generation": generation, "running": running, "phase": running ? "running" : "idle",
                        "openTools": [String](), "queue": prompts.compactMap { $0["commandId"] as? String },
                        "questions": Array(questions.keys), "lastSeq": seq[generation] ?? 0,
                        "replica": ["offset": meta.replica.offset, "sha256": meta.replica.sha256],
                        "commands": commands.map { ["id": $0.key, "journaled": true, "givenToPi": $0.value.givenToPi, "marker": $0.value.marker] },
                        "folder": ["workspaceId": meta.workspaceId, "mode": "direct", "held": running]]
        if let model = config["model"] as? String { h["coreSettings"] = ["model": model] }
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

    // MARK: Core's prompts

    func command(_ f: Frame, payload: Frame) {
        guard let commandId = f["commandId"] as? String, let message = payload["message"] as? String else {
            return host.refuse(f["commandId"] as? String, "bad_request", "A prompt needs its message.")
        }
        if payload["atlas"] as? Bool == true, host.folder(meta.workspaceId)?.atlasDelegation != true {
            return host.refuse(commandId, "registration_disabled", "Atlas delegation is off for this folder on this computer.")
        }
        guard host.folder(meta.workspaceId)?.appControl == true else {
            return host.refuse(commandId, "registration_disabled", "App control is off for this folder on this computer.")
        }
        if commands[commandId] == nil {
            commands[commandId] = (false, false)
            let text = message.replacingOccurrences(of: #"^\[Core command [0-9a-f-]{36} [0-9a-f-]{36}\]\n"#, with: "", options: .regularExpression)
            note(["type": "prompt_admitted", "requestKey": "core:\(commandId)", "commandId": commandId, "by": "core", "text": String(text.prefix(4000)), "core": true])
            prompts.append(["commandId": commandId, "payload": payload])
        }
        host.channel.send(["type": "receipt", "chatId": chatId, "generation": f["generation"] as? Int ?? 0, "commandId": commandId,
                           "givenToPi": commands[commandId]?.givenToPi ?? false])
        deliver()
    }

    private func deliver() {
        guard !delivering, let next = prompts.first else { return }
        guard ready else { return startEngine() }
        delivering = true
        let commandId = next["commandId"] as! String
        let payload = next["payload"] as! Frame
        var rpc: Frame = ["type": "prompt", "message": payload["message"] as! String,
                          "streamingBehavior": payload["streamingBehavior"] as? String ?? "followUp"]
        if let images = payload["images"] { rpc["images"] = images }
        commands[commandId]?.givenToPi = true
        host.channel.send(["type": "receipt", "chatId": chatId, "generation": generation, "commandId": commandId, "givenToPi": true])
        call(rpc, timeout: 1800) { [self] r in
            prompts.removeFirst()
            delivering = false
            let key = "core:\(commandId)"
            if r["success"] as? Bool == true {
                note(["type": "prompt_delivered", "requestKey": key, "commandId": commandId,
                      "disposition": (r["data"] as? Frame)?["disposition"] as? String ?? "started"])
            } else {
                note(["type": "prompt_failed", "requestKey": key, "commandId": commandId, "code": "engine_error",
                      "message": String((r["error"] as? String ?? "Pi refused the prompt.").prefix(2000))])
            }
            deliver()
        }
    }

    // MARK: Pi

    private func startEngine() {
        guard !starting, process == nil else { return }
        starting = true
        Task {
            do {
                let runtime = try await host.runtime()
                let ext = try await host.extensionPath()
                host.queue.async { self.launch(runtime, ext) }
            } catch {
                host.queue.async { self.failStart(error.localizedDescription) }
            }
        }
    }

    private func failStart(_ message: String) {
        starting = false
        lastError = message
        for p in prompts {
            let id = p["commandId"] as! String
            note(["type": "prompt_failed", "requestKey": "core:\(id)", "commandId": id, "code": "engine_failed", "message": String(message.prefix(2000))])
        }
        prompts = []
        host.changed()
    }

    private func launch(_ runtime: PiRuntime, _ ext: URL) {
        meta.generation = max(meta.generation, journal.last?.g ?? 0) + 1
        try? save()
        keys = (model: "acm_" + Self.secret(), internal: "aci_" + Self.secret())
        do {
            let agent = try HostPaths.directory(dir.appendingPathComponent("pi"))
            try writeAgent(agent)
            let p = Process()
            p.executableURL = runtime.node
            let c = config
            p.arguments = [runtime.entry.path, "--session", sessionFile.path, "--model", "adastrion/\(c["model"] as? String ?? "SmartModel")",
                           "--thinking", c["thinking"] as? String ?? "off", "--no-approve", "--no-extensions", "-e", ext.path]
            p.currentDirectoryURL = URL(fileURLWithPath: meta.cwd)
            p.environment = environment(agent)
            let input = Pipe(), output = Pipe(), errors = Pipe()
            p.standardInput = input; p.standardOutput = output; p.standardError = errors
            output.fileHandleForReading.readabilityHandler = { [weak self] h in
                let data = h.availableData
                guard let self else { return }
                self.host.queue.async { self.read(data) }
            }
            stderrTail = Data()
            errors.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                self?.host.queue.async { self?.stderrTail.append(d); if (self?.stderrTail.count ?? 0) > 8192 { self?.stderrTail = self!.stderrTail.suffix(4096) } }
            }
            let g = generation
            p.terminationHandler = { [weak self] proc in
                output.fileHandleForReading.readabilityHandler = nil
                self?.host.queue.async { self?.exited(proc, generation: g, stderr: String(decoding: self?.stderrTail.suffix(1000) ?? Data(), as: UTF8.self)) }
            }
            try p.run()
            process = p
            stdin = input.fileHandleForWriting
            host.register(self)
            note(["type": "engine_started", "pid": Int(p.processIdentifier), "containment": "none"])
            handshake(ext)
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
    private func handshake(_ ext: URL) {
        call(["type": "get_commands"], timeout: 30) { [self] r in
            let commands = ((r["data"] as? Frame)?["commands"] as? [Frame]) ?? []
            guard commands.filter({ $0["name"] as? String == "adastrion-auth" }).count == 1 else {
                return engineFailed("The Adastrion Pi extension did not load.")
            }
            call(["type": "prompt", "message": "/adastrion-auth \(keys.internal)"], timeout: 630) { [self] r in
                guard r["success"] as? Bool == true, (r["data"] as? Frame)?["disposition"] as? String == "handled" else {
                    return engineFailed("The Adastrion Pi extension refused its key: \(r["error"] as? String ?? "no answer")")
                }
                call(["type": "get_state"], timeout: 30) { [self] r in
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
        process?.terminate()
    }

    private func exited(_ p: Process, generation g: Int, stderr: String) {
        guard p === process else { return }
        process = nil; stdin = nil; ready = false; starting = false; delivering = false
        host.unregister(self)
        let pending = waiting
        waiting = [:]
        for (_, done) in pending { done(["type": "response", "success": false, "error": "Pi exited."]) }
        if running || p.terminationStatus != 0, lastError == nil { lastError = "Pi exited (\(p.terminationStatus)). \(stderr)" }
        running = false
        for id in Array(questions.keys) { note(["type": "question_resolved", "id": id, "outcome": "expired", "by": "host", "reason": "engine_exited"]) }
        questions = [:]
        note(["type": "engine_exited", "reason": p.terminationReason == .exit ? "exit" : "signal", "code": Int(p.terminationStatus),
              "cleanup": "confirmed", "empty": true], at: g)
        replicate()
        host.changed()
        if !prompts.isEmpty { deliver() }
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
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: rpc) else { return }
        data.append(0x0a)
        try? stdin.write(contentsOf: data)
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

    private func event(_ type: String, _ record: Frame) {
        if Self.facts.contains(type) { return }
        switch type {
        case "agent_start": running = true; host.changed()
        case "agent_settled": running = false; host.changed()
        case "extension_ui_request":
            if ["select", "input", "confirm", "editor"].contains(record["method"] as? String ?? ""), let id = record["id"] as? String {
                questions[id] = record
                host.changed()
            }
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
        guard parts.count == 2, commands[parts[0]]?.marker == false else { return }
        let needle = Data(text[m].utf8)
        let g = generation
        func look(_ tries: Int) {
            if (try? Data(contentsOf: sessionFile, options: .mappedIfSafe))?.range(of: needle) != nil {
                commands[parts[0]]?.marker = true
                note(["type": "command_received", "requestKey": "core:\(parts[0])", "commandId": parts[0], "nonce": parts[1]], at: g)
            } else if tries > 0 {
                host.queue.asyncAfter(deadline: .now() + 0.1) { look(tries - 1) }
            }
        }
        look(20)
    }

    // MARK: answers and stops

    func answer(_ f: Frame) {
        let id = f["questionId"] as? String ?? "", key = f["requestKey"] as? String ?? ""
        let response = f["response"] as? Frame ?? [:]
        var ack: Frame = ["type": "answer.ack", "chatId": chatId, "questionId": id, "requestKey": key]
        guard questions[id] != nil, ready else { ack["status"] = "invalid"; return host.channel.send(ack) }
        if f["atlas"] as? Bool == true, host.folder(meta.workspaceId)?.atlasDelegation != true { ack["status"] = "invalid"; return host.channel.send(ack) }
        var reply: Frame = ["type": "extension_ui_response", "id": id]
        if response["cancelled"] as? Bool == true { reply["cancelled"] = true }
        else if let confirmed = response["confirmed"] as? Bool { reply["confirmed"] = confirmed }
        else if let value = response["value"] as? String, value.utf8.count <= 65536 { reply["value"] = value }
        else { return host.channel.send(["type": "error", "code": "bad_answer", "message": "The answer is malformed.", "ref": key]) }
        write(reply)
        questions[id] = nil
        note(["type": "question_resolved", "id": id, "outcome": reply["cancelled"] != nil ? "cancelled" : "answered", "by": "core",
              "requestKey": key, "response": response])
        ack["status"] = "accepted"; ack["resolvedBy"] = "core"; ack["response"] = response
        host.channel.send(ack)
        host.changed()
    }

    /// Clears Pi's queue, cancels its open questions and aborts the run; prompts not yet given to Pi fail as stopped.
    func stop(_ f: Frame, by: String = "core") {
        let key = f["requestKey"] as? String ?? "stop:\(UUID().uuidString.lowercased())"
        note(["type": "stop_requested", "by": by, "requestKey": key])
        let queued = delivering ? Array(prompts.dropFirst()) : prompts
        prompts = delivering ? Array(prompts.prefix(1)) : []
        for p in queued {
            let id = p["commandId"] as! String
            note(["type": "prompt_failed", "requestKey": "core:\(id)", "commandId": id, "code": "stopped", "message": "Stopped before it reached Pi."])
        }
        let finish: (Bool) -> Void = { [self] acked in
            note(["type": "stop_result", "by": by, "requestKey": key, "generation": generation, "confirmed": true, "cleanup": "confirmed",
                  "abortAcked": acked, "killed": false])
            if f["type"] != nil {
                host.channel.send(["type": "stop.ack", "chatId": chatId, "generation": f["generation"] as? Int ?? generation, "requestKey": key,
                                   "confirmed": true, "cleanup": "confirmed"])
            }
            running = false
            host.changed()
        }
        guard ready else { return finish(false) }
        write(["type": "clear_queue"])
        for id in questions.keys { write(["type": "extension_ui_response", "id": id, "cancelled": true]) }
        call(["type": "abort"], timeout: 30) { r in finish(r["success"] as? Bool == true) }
    }

    /// Ends the Pi process (forget folder, sign-out, quit).
    func close() { process?.terminate() }

    static func secret() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL }
}
#endif
