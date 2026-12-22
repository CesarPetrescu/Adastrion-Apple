// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct Post: Identifiable {
    /// `role:timestamp` (a tool result: its call id), which live frames share with the saved message. A second saved
    /// message with the same role and time gets its entry id appended (see `Transcript.page`).
    public internal(set) var id: String
    /// Core's entry id for a saved message (empty for a live frame).
    var entry = ""
    public var role: String
    public var text: String
    public var photos: [String]
    /// Generated UI specs (show_ui arguments) in this message; `Transcript.posts` drops failed and superseded ones.
    public var visuals: [Record]
    /// The show_ui call ids, parallel to `visuals`.
    var visualCalls: [String]
    public var tool: String
    public var failed: Bool
    /// Names of files Core inlined into a user message; `text` no longer holds their blocks.
    public var files: [String] = []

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
        let shows = blocks.filter { $0.text("type") == "toolCall" && $0.text("name") == "show_ui" && !$0.object("arguments").records("blocks").isEmpty }
        visuals = shows.map { $0.object("arguments") }
        visualCalls = shows.map { $0.text("id") }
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
        if role == "user" { (text, files) = Post.splitAttachments(text) }
        if !tool.isEmpty { text = String(text.prefix(12_000)) }
    }

    // Core's prompt markers (a chat file block, or an agent's upload list) and pi's trailing "[Image: …]" resize notes.
    private static let attachmentBlocks = try! NSRegularExpression(pattern:
        #"\n\n<attachments>\n[\s\S]*?\n</attachments>(?=(?:\n+\[Image: [^\n]*\])*$)|\n\n<attachment name="([^"]+)" mime="[^"]*">\n[\s\S]*?\n</attachment>"#)
    private static let uploadLine = try! NSRegularExpression(pattern: #"(?m)^- /chat/uploads/(.+?) \(\d+ bytes"#)
    private static let imageNotes = try! NSRegularExpression(pattern: #"(?:(?:^|\n+)\[Image: [^\n]*\])+$"#)

    /// The text a person typed and the files Core inlined after it, as the web and Android clients show them.
    static func splitAttachments(_ raw: String) -> (text: String, files: [String]) {
        let all = raw as NSString
        var text = "", files: [String] = [], last = 0
        for match in attachmentBlocks.matches(in: raw, range: NSRange(location: 0, length: all.length)) {
            text += all.substring(with: NSRange(location: last, length: match.range.location - last))
            last = NSMaxRange(match.range)
            if match.range(at: 1).location != NSNotFound { files.append(all.substring(with: match.range(at: 1))); continue }
            let block = all.substring(with: match.range) as NSString
            files += uploadLine.matches(in: block as String, range: NSRange(location: 0, length: block.length))
                .map { block.substring(with: $0.range(at: 1)) }
        }
        text += all.substring(from: last)
        text = imageNotes.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        return (text, files.map { $0.replacingOccurrences(of: "^[0-9a-f]{8}-", with: "", options: .regularExpression) })
    }
}

/// A show_ui stepper or slider whose numbers pass Core's checks, so building the control can't trap; nil otherwise.
public struct NumberInput: Equatable {
    public let value: Double
    public let step: Double
    public let range: ClosedRange<Double>

    public init?(_ block: Record) {
        var n: [String: Double] = [:]
        for key in ["value", "min", "max", "step"] {
            guard let raw = block.fields[key] else { continue }
            guard let number = (raw as? NSNumber)?.doubleValue, number.isFinite else { return nil }
            n[key] = number
        }
        let slider = block.text("kind") == "slider"
        guard let value = n["value"], n["step"].map({ $0 > 0 }) ?? true, !slider || (n["min"] != nil && n["max"] != nil) else { return nil }
        let low = n["min"] ?? -.greatestFiniteMagnitude, high = n["max"] ?? .greatestFiniteMagnitude
        guard low < high, low <= value, value <= high else { return nil }
        (self.value, self.step, range) = (value, n["step"] ?? (slider && high - low <= 2 ? 0.01 : 1), low...high)
    }

    /// A changed value on the input's grid: a whole number of steps (float noise dropped at 12 significant digits), within the range.
    public func settle(_ v: Double) -> Double {
        let steps = (v / step).rounded(.down), whole = v / step - steps >= 0.5 ? steps + 1 : steps
        let clean = Double(String(format: "%.11e", whole * step)) ?? whole * step
        return min(max(clean, range.lowerBound), range.upperBound)
    }
}

/// A snapshot replaces the live tail. Durable messages win once their run is over.
/// Pi uses a stable timestamp per role and a call ID for tool results.
public struct Transcript {
    public private(set) var history: [Post] = []
    public private(set) var live: [Post] = []
    public private(set) var before: String?
    public private(set) var deliveries: [Record] = []
    public private(set) var questions: [Record] = []
    public private(set) var running = false
    public private(set) var activity = ""
    private var loadedEarlier = false
    private var streamingID: String?
    private var parts: [Int: String] = [:]
    private var calls: [String: String] = [:]
    public init() {}

    public var posts: [Post] {
        let ids = Set(live.map(\.id))
        return Self.settleVisuals(history.filter { !ids.contains($0.id) } + live)
    }

    /// As on the web: a show_ui call whose result failed draws no visual (Core refused its spec), and its error row
    /// goes too once a later show_ui in the same turn did not fail. Results are matched by call id.
    static func settleVisuals(_ posts: [Post]) -> [Post] {
        let failed = Set(posts.filter { $0.role == "toolResult" && $0.failed }.map { String($0.id.dropFirst(5)) })
        var retried = Set<String>(), pending: [String] = []
        for post in posts {
            if post.role == "user" { pending = [] }
            if post.role == "assistant" {
                for call in post.visualCalls {
                    if failed.contains(call) { pending.append(call) } else { retried.formUnion(pending); pending = [] }
                }
            }
        }
        return posts.compactMap { post in
            if post.role == "toolResult", post.tool == "show_ui", retried.contains(String(post.id.dropFirst(5))) { return nil }
            var post = post
            let keep = post.visualCalls.map { !failed.contains($0) }
            post.visuals = zip(post.visuals,keep).filter(\.1).map(\.0)
            post.visualCalls = zip(post.visualCalls,keep).filter(\.1).map(\.0)
            return post
        }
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
        if !older && acceptState { deliveries = detail.records("commands") }
        let entries = detail.records("messages")
        // a saved message is its entry: an entry already shown stays as it is, while two messages Pi stamped with one time
        // both show (on one page or across pages), the later-read one's id naming its entry
        let key = { (post: Post) in post.entry.isEmpty ? post.id : post.entry }
        // Preserve pages the reader requested only if the new tail overlaps the same history.
        var kept = older ? history : []
        if !older, loadedEarlier, detail.flag("older"), let first = entries.first?.text("entryId"), !first.isEmpty,
           let overlap = history.firstIndex(where: { $0.entry == first }) {
            kept = Array(history[..<overlap])
        }
        var seen = Set(kept.map(key)), ids = Set(kept.map(\.id))
        let rows = entries.compactMap { item -> Post? in
            var row = Post(item.object("message"), fallback: item.text("entryId"))
            row.entry = item.text("entryId")
            guard row.role != "system", !row.role.isEmpty, seen.insert(key(row)).inserted else { return nil }
            if !ids.insert(row.id).inserted { row.id += "#" + row.entry; ids.insert(row.id) }
            return row
        }
        if older {
            history = rows + history
        } else {
            if acceptState {
                state(detail.object("run"))
                if !running { resetTail() }
            }
            history = kept + rows
        }
        loadedEarlier = older || !kept.isEmpty
        if !older && !kept.isEmpty { return }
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
        case "command.updated":
            let command = frame.object("command")
            guard !command.id.isEmpty else { return }
            deliveries.removeAll { $0.id == command.id }
            deliveries.insert(command,at:0)
            if deliveries.count > 100 { deliveries.removeLast() }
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

/// Compare motion inside the scroll view separately from the height of a streaming message.
public struct TranscriptViewport: Equatable, Sendable {
    let offset: CGFloat
    let width: CGFloat
    let visibleHeight: CGFloat
    let height: CGFloat
    public let atBottom: Bool

    public init(bounds: CGRect, height: CGFloat, reserved: CGFloat = 0) {
        offset = bounds.minY
        width = bounds.width
        visibleHeight = bounds.height
        self.height = height
        atBottom = max(height, reserved) - bounds.maxY <= 0.25
    }

    /// Reserve the space already seen, so a link closing cannot clamp the reader to the new end. It is a third of the
    /// view at most, so some of the reply always stays in sight.
    public func minimumHeight(after previous: Self?, reserved: CGFloat, live: Bool, following: Bool) -> CGFloat {
        // Lines wrap anew at another width. Another height only changes how much may stay reserved.
        if width != previous?.width { return live && following ? height : 0 }
        let kept = min(max(height, reserved), height + visibleHeight / 3)
        if !following { return min(kept, max(0, offset + visibleHeight + 1)) }
        return live ? kept : 0
    }

    public func follows(after previous: Self?, following: Bool) -> Bool {
        guard let previous, width == previous.width, visibleHeight == previous.visibleHeight else { return following }
        if offset < previous.offset && !atBottom { return false }
        if offset > previous.offset && atBottom { return true }
        return following
    }
}
