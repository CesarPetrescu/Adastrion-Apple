// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A temporary chat or agent: Core's private session (`GET /api/private/status`, socket `/api/private/connect`), as on
/// the web and Android. Its messages and files live in the worker's memory only, so there is no chat row, history or
/// recents entry; leaving the screen or the app, a lost connection or ten idle minutes delete it, with no restore.
/// This is the screen's copy of it, fed one socket frame at a time. Nothing here is saved.
public struct TemporarySession {
    public enum Phase { case new, starting, ready, ended }
    public private(set) var phase = Phase.new
    public var mode = "agent"
    public var harness = "pi"
    public private(set) var model = ""
    public var thinking = "off"
    public private(set) var models: [Record] = []
    /// nil until the status is read.
    public private(set) var enabled: Bool?
    public private(set) var transcript = Transcript()
    public private(set) var running = false
    public private(set) var stopping = false
    public private(set) var deadline: Date?
    public var notice = ""
    /// What the person is typing. Every end of the session clears it, so nothing of it reaches the next one.
    public var draft = ""
    private var failure = ""
    public init() {}

    public var active: Bool { phase == .starting || phase == .ready }
    public var selected: Record? { models.first { $0.id == model } }
    /// Core runs these models with Pi only.
    public var piOnly: Bool { selected.map { $0.flag("piOnly") || $0.flag("premium") || $0.flag("verified") } ?? false }

    /// Core's limit on a prompt, in UTF-16 units as JavaScript counts them.
    public static let limit = 100_000
    /// The draft's length when it is over `limit`, so the screen can say so before Send.
    public var overLimit: Int? { draft.utf16.count > Self.limit ? draft.utf16.count : nil }

    public mutating func status(_ value: Record) {
        enabled = value.flag("enabled")
        models = value.records("models")
        model = ""
        if !value.text("unavailable").isEmpty { notice = "Temporary sessions are unavailable: " + value.text("unavailable") }
        if let first = models.first { choose(first.id) }
    }

    public mutating func unavailable() {
        enabled = false
        models = []
        model = ""
        notice = "Temporary sessions are unavailable."
    }

    /// The model is chosen before the session starts; its reasoning levels and harness follow it.
    public mutating func choose(_ id: String) {
        guard phase == .new, let pick = models.first(where: { $0.id == id }) else { return }
        model = id
        thinking = Self.clamp(thinking, pick.strings("thinkingLevels"))
        if piOnly { harness = "pi" }
    }

    static let order = ["off", "low", "medium", "high", "max"]
    /// The same level or the next one up the model has, else its highest.
    static func clamp(_ level: String, _ levels: [String]) -> String {
        guard !levels.isEmpty, !levels.contains(level) else { return level }
        let rank = { (l: String) in order.firstIndex(of: l) ?? 0 }
        return order[rank(level)...].first(where: levels.contains) ?? levels.max { rank($0) < rank($1) } ?? level
    }

    /// Call before opening the socket.
    public mutating func start() -> Bool {
        guard phase == .new, enabled == true, !model.isEmpty else { return false }
        phase = .starting
        notice = ""
        failure = ""
        return true
    }

    /// One frame from Core; returns the frames to send back.
    public mutating func receive(_ frame: Record) -> [[String: Any]] {
        switch frame.text("type") {
        case "hello" where phase == .starting:
            return [["type": "start", "mode": mode, "harness": piOnly ? "pi" : harness, "model": model, "thinking": thinking]]
        case "ready" where phase == .starting:
            phase = .ready
        case "state":
            running = frame.flag("running")
            // epoch milliseconds, often fractional
            deadline = (frame.fields["deadline"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            if !running { stopping = false }
        case "event":
            // the person's own words are on screen already (prompt)
            let event = frame.object("event")
            if event.object("message").text("role") != "user" { transcript.frame(Record(["type": "pi", "event": event.fields])) }
        case "failure":
            failure = frame.text("message", "Temporary request failed.")
            notice = failure
        case "ended":
            end()
            notice = failure
        default: break
        }
        return []
    }

    /// Sends the draft. One over `limit` stays as it is, never cut.
    public mutating func prompt(now: Date = Date()) -> [String: Any]? {
        let text = draft
        guard phase == .ready, !running, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, overLimit == nil else { return nil }
        let message: [String: Any] = ["role": "user", "content": text, "timestamp": Int(now.timeIntervalSince1970 * 1000)]
        transcript.frame(Record(["type": "pi", "event": ["type": "message_end", "message": message]]))
        running = true
        notice = ""
        failure = ""
        draft = ""
        return ["type": "prompt", "text": text, "thinking": thinking]
    }

    public mutating func stop() -> [String: Any]? {
        guard phase == .ready, running, !stopping else { return nil }
        stopping = true
        return ["type": "stop"]
    }

    /// Clears everything the screen held. The model choice stays for a new session.
    public mutating func end() {
        transcript = Transcript()
        running = false
        stopping = false
        deadline = nil
        notice = ""
        draft = ""
        if phase != .new { phase = .ended }
    }

    /// The socket closed or failed without an `ended` frame.
    public mutating func closed() {
        guard active else { return }
        end()
        notice = failure.isEmpty ? "The connection closed. Start a new temporary session to continue." : failure
    }

    /// Back to the start screen; read the status again.
    public mutating func again() {
        mode = "agent"
        phase = .new
        notice = ""
        failure = ""
        enabled = nil
    }

    public func line(now: Date = Date()) -> String {
        if phase == .starting { return "Preparing temporary workspace…" }
        if stopping { return "Stopping…" }
        if running { return "Working…" }
        guard let deadline else { return "Ready" }
        return "Deletes in \(max(0, min(10, Int((deadline.timeIntervalSince(now) / 60).rounded(.up))))) min"
    }
}

extension CoreAPI {
    /// A temporary session's socket. Its cookie is checked again at every presence frame.
    public func temporarySocket() throws -> URLSessionWebSocketTask {
        let task = session.webSocketTask(with: try request("/api/private/connect", socket: true))
        task.maximumMessageSize = 4 * 1024 * 1024
        return task
    }
}
