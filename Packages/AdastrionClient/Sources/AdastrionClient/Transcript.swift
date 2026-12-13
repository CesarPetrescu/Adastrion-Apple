// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct Post: Identifiable {
    public let id: String
    public var role: String
    public var text: String
    public var photos: [String]
    /// Generated UI specs (show_ui arguments) in this message.
    public var visuals: [Record]
    public var tool: String
    public var failed: Bool

    init(_ message: Record, fallback: String = UUID().uuidString) {
        role = message.text("role")
        tool = message.text("toolName")
        failed = message.flag("isError") || message.text("stopReason") == "error"
        let stamp = (message.fields["timestamp"] as? NSNumber)?.stringValue ?? fallback
        id = role == "toolResult" ? "tool:" + message.text("toolCallId", fallback) : "\(role):\(stamp)"
        let blocks = message.records("content")
        photos = blocks.filter { $0.text("type") == "image" }.compactMap { block in
            let source = block.text("url", block.text("data"))
            return source.isEmpty ? nil : source
        }
        visuals = blocks.filter { $0.text("type") == "toolCall" && $0.text("name") == "show_ui" }
            .map { $0.object("arguments") }.filter { !$0.records("blocks").isEmpty }
        let plain = blocks.compactMap { part -> String? in
            switch part.text("type") {
            case "text": return part.text("text")
            case "toolCall": return "› " + part.text("name", "Tool")
            default: return nil
            }
        }.joined(separator: "\n")
        text = message.text("content", plain)
        if role == "bashExecution" { text = message.text("command") + "\n" + message.text("output") }
        if text.isEmpty { text = message.text("summary", message.text("errorMessage")) }
        if !tool.isEmpty { text = String(text.prefix(12_000)) }
    }
}

/// A snapshot replaces the live tail. Durable messages win once their run is over.
/// Pi uses a stable timestamp per role and a call ID for tool results.
public struct Transcript {
    public private(set) var history: [Post] = []
    public private(set) var live: [Post] = []
    public private(set) var before: String?
    public private(set) var questions: [Record] = []
    public private(set) var running = false
    public private(set) var activity = ""
    private var streamingID: String?
    private var parts: [Int: String] = [:]
    private var calls: [String: String] = [:]
    public init() {}

    public var posts: [Post] {
        let ids = Set(live.map(\.id))
        return history.filter { !ids.contains($0.id) } + live
    }

    public func matches(_ query: String) -> [String] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        return posts.filter {
            $0.text.localizedStandardContains(term) || $0.tool.localizedStandardContains(term)
        }.map(\.id)
    }

    private mutating func state(_ run: Record) {
        running = run.flag("running")
        questions = run.records("pendingUi")
        activity = running ? run.text("phase", "Working") : ""
    }

    public mutating func page(_ detail: Record, older: Bool = false, acceptState: Bool = true) {
        let entries = detail.records("messages")
        var seen = Set<String>()
        let rows = entries.compactMap { item -> Post? in
            let row = Post(item.object("message"), fallback: item.text("entryId"))
            guard row.role != "system", !row.role.isEmpty, seen.insert(row.id).inserted else { return nil }
            return row
        }
        if older {
            history = rows + history.filter { !seen.contains($0.id) }
        } else {
            if acceptState {
                state(detail.object("run"))
                if !running { resetTail() }
            }
            history = rows
        }
        before = detail.flag("older") ? entries.first?.text("entryId") : nil
    }

    private mutating func resetTail() {
        calls.removeAll()
        parts.removeAll()
        live.removeAll()
        streamingID = nil
    }

    public mutating func frame(_ frame: Record) {
        switch frame.text("type") {
        case "run.snapshot":
            resetTail()
            state(frame.object("run"))
            for event in frame.records("events") { apply(event) }
        case "run.state": state(frame.object("run"))
        case "pi": apply(frame.object("event"))
        case "ui.request":
            let q = frame.object("request")
            questions.removeAll { $0.id == q.id }
            questions.append(q)
        case "ui.resolved": questions.removeAll { $0.id == frame.id }
        default: break
        }
    }

    private mutating func upsert(_ row: Post, replacing: String? = nil) {
        guard !row.role.isEmpty, row.role != "system" else { return }
        if let i = live.firstIndex(where: { $0.id == row.id || $0.id == replacing }) { live[i] = row }
        else { live.append(row) }
    }

    private mutating func apply(_ event: Record) {
        switch event.text("type") {
        case "message_start":
            var row = Post(event.object("message"))
            if row.role == "assistant" {
                parts.removeAll()
                streamingID = row.id
                row.text = ""
            }
            upsert(row)
        case "message_update":
            let delta = event.object("assistantMessageEvent")
            let index = delta.number("contentIndex") ?? 0
            switch delta.text("type") {
            case "text_delta": parts[index, default: ""] += delta.text("delta")
            case "text_end": parts[index] = delta.text("content", parts[index] ?? "")
            case "toolcall_start": activity = delta.text("toolName", "Using a tool")
            case "thinking_start": activity = "Thinking"
            default: return
            }
            if let i = live.lastIndex(where: { $0.id == streamingID }) {
                live[i].text = parts.keys.sorted().compactMap { parts[$0] }.joined(separator: "\n")
            }
        case "message_end":
            let row = Post(event.object("message"))
            upsert(row, replacing: row.role == "assistant" ? streamingID : nil)
            if row.role == "assistant" { streamingID = nil }
        case "tool_execution_start", "tool_execution_update", "tool_execution_end":
            let id = event.text("toolCallId")
            let name = event.text("toolName", calls[id] ?? "Tool")
            calls[id] = name
            let ended = event.text("type") == "tool_execution_end"
            activity = ended ? "Working" : name
            let result = event.object(ended ? "result" : "partialResult")
            let row = result.merging(["role": "toolResult", "toolName": name, "toolCallId": id, "isError": event.flag("isError")])
            upsert(Post(row))
        default: break
        }
    }
}
