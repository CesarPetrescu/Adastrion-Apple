// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How a label reads: fine, needs a look, broken, or plain.
public enum CodeTone { case ok, warn, error, neutral }

/// The names a Code session is shown with (GET /api/code/names): every device a session ran on, a signed-out one flagged
/// `revoked`, and every folder a session uses unless it was forgotten. Before they answer, the workspace's own lists stand
/// in (`named` false), so a missing one reads neutrally.
public struct CodeNames {
    public var devices: [Record]
    public var workspaces: [Record]
    public var named: Bool
    public init(devices: [Record] = [], workspaces: [Record] = [], named: Bool = true) {
        self.devices = devices
        self.workspaces = workspaces
        self.named = named
    }
    public init(_ response: Record) { self.init(devices: response.records("devices"), workspaces: response.records("workspaces")) }

    public func device(_ execution: Record) -> String {
        if let d = devices.first(where: { $0.id == execution.text("deviceId") }) {
            let name = d.text("name", "Computer")
            return d.flag("revoked") ? name + " (signed out)" : name
        }
        if execution.text("connection") == "revoked" { return "Signed-out device" }
        return named ? "Unknown device" : "Computer"
    }

    /// The device's own name (no "signed out"), for a terminal holder's line and the stop's words.
    public func deviceName(_ execution: Record) -> String? {
        devices.first { $0.id == execution.text("deviceId") }.map { $0.text("name") }.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func folder(_ execution: Record) -> (name: String, path: String?, git: Bool) {
        guard let w = workspaces.first(where: { $0.id == execution.text("workspaceId") }) else {
            return (named ? "Removed folder" : "Folder", nil, false)
        }
        let path = w.text("displayPath")
        return (w.text("name", "Folder"), path.isEmpty ? nil : path, !w.text("gitRoot").isEmpty)
    }
}

/// A Code session's details as the web's session line and Android's Session sheet show them.
public struct CodeSessionDetails {
    public let device: String
    public let connection: String
    public let connectionLabel: (text: String, tone: CodeTone)
    public let environment: String
    public let folder: String
    /// The worktree's path, else the folder's.
    public let path: String?
    public let branch: String?
    public let mode: String
    public let base: String?
    public let controller: String
    public let mine: Bool
    /// Someone else holds control: messages wait, stopping and answering do not.
    public let otherHolds: Bool
    public let resume: String
    public let queue: (chip: String, detail: String)?

    public init(chat: Record, names: CodeNames, client: Controller) {
        let ex = chat.execution, place = names.folder(ex), tree = ex.object("worktree"), holder = ex.object("controller")
        device = names.device(ex)
        connection = CodeSession.connection(ex)
        connectionLabel = CodeSession.connectionLabel(connection)
        environment = CodeSession.environment(ex.object("environment"))
        folder = place.name
        path = tree.text("path").isEmpty ? place.path : tree.text("path")
        branch = tree.text("branch").isEmpty ? nil : tree.text("branch")
        base = tree.text("baseCommit").isEmpty ? nil : tree.text("baseCommit")
        mode = CodeSession.mode(ex.text("mode"))
        controller = CodeSession.controller(holder, client: client, device: names.deviceName(ex))
        mine = !holder.text("kind").isEmpty && client.owns(holder)
        otherHolds = !holder.text("kind").isEmpty && !mine
        resume = CodeSession.resumeCommand(chat.id)
        let q = ex.object("queue")
        queue = q.text("kind").isEmpty ? nil : (CodeSession.queueChip(q), CodeSession.queueDetail(q, computer: names.deviceName(ex), folder: place.name))
    }
}

/// One message in the delivery list: what it waits for, or why it stopped.
public struct DeliveryRow: Identifiable {
    public let command: Record
    public let label: String
    public let tone: CodeTone
    /// The command's own note when the label does not already say it.
    public let note: String?
    /// A prompt the device has not confirmed yet: the screen reads again while one waits.
    public let waiting: Bool
    /// Core would take a retry now: the device is not signed out and no new boot waits to be resumed.
    var retryable = true
    public var id: String { command.id }
    /// Failed or in review: Dismiss is offered, and Retry after review for a message Core would send.
    public var review: Bool { ["failed", "recovery"].contains(command.text("state")) }
    public var retry: Bool { review && command.text("kind") == "prompt" && retryable }
}

/// The session page's reads (GET /api/chats/:id), numbered as they start, against Retry and Dismiss on its rows. Core
/// takes a retry of a command it already cancelled as a new message, so a row acted on stays hidden until a read that
/// began after the action's request ended comes back; any answer from a read begun earlier (or while one is on its way)
/// is dropped whole, since it can hold the row as it was.
public struct SessionReads {
    private var started = 0, settledAfter = 0, acting = 0
    private var hidden = Set<String>()
    public init() {}

    /// A read starts: its number, for `fresh` and `finish`.
    public mutating func begin() -> Int { started += 1; return started }
    /// Retry or Dismiss on a row: it hides now.
    public mutating func act(on id: String) { hidden.insert(id); acting += 1 }
    /// That action's request ended, sent or not: only reads begun from now on can say what became of the row.
    public mutating func acted() { acting = max(0, acting - 1); settledAfter = started }
    /// Whether a read's answer may be shown: none is on its way, and the read began after the last one ended.
    public func fresh(_ read: Int) -> Bool { acting == 0 && read > settledAfter }
    /// A read came back: true when its answer applies, which shows the rows it lists as they now are.
    public mutating func finish(_ read: Int) -> Bool {
        guard fresh(read) else { return false }
        hidden.removeAll()
        return true
    }
    public func hides(_ id: String) -> Bool { hidden.contains(id) }
}

/// A diff page's line with its old and new numbers.
public struct DiffRow {
    public enum Kind { case hunk, add, del, ctx, meta }
    public let kind: Kind
    public let text: String
    public let old: Int?
    public let new: Int?
}

/// Delivery list actions (GET/POST /api/chats/:id/commands/:commandId): read the whole text, send a reviewed message
/// again as a new one, or drop it.
public enum DeliveryAction {
    case read, retry, dismiss

    public func change(for command: Record, in chat: String) throws -> Change {
        guard UUID(uuidString: chat) != nil, UUID(uuidString: command.id) != nil, command.text("chatId", chat) == chat else {
            throw CoreError("This message is no longer available.")
        }
        let path = "/api/chats/\(chat)/commands/\(command.id)"
        if self == .read { return Change(path, "GET") }
        guard ["failed", "recovery"].contains(command.text("state")) else {
            throw CoreError("Only a failed message or one in review can be retried or dismissed.")
        }
        if self == .retry && command.text("kind") != "prompt" { throw CoreError("Only a message can be sent again.") }
        return Change(path, "POST", ["action": self == .retry ? "retry" : "dismiss"])
    }
}

/// Decisions apply only to the exact set displayed when the person confirmed.
public struct HeldQueue: Equatable {
    public let chat: String
    public let saved, reviews: [String]
    public init?(_ commands: [Record], chat: String) {
        let active = commands.filter { $0.text("state") == "recovery" || ($0.text("state") == "saved" && $0.text("kind") == "prompt") }
        guard UUID(uuidString: chat) != nil, active.allSatisfy({
            $0.text("chatId",chat) == chat && UUID(uuidString:$0.id) != nil && !["atlas","room"].contains($0.text("source"))
        }) else { return nil }
        self.chat = chat
        saved = active.filter { $0.text("state") == "saved" }.map(\.id)
        reviews = active.filter { $0.text("state") == "recovery" }.map(\.id)
        if saved.isEmpty || reviews.isEmpty { return nil }
    }
    private var snapshot: [String:[String]] { ["saved":saved,"reviews":reviews] }
    public func resolve(discard: Bool) -> Change {
        Change("/api/chats/\(chat)/queue-review", "POST", ["action": discard ? "discard" : "resume", "queue": snapshot])
    }
    public func retry(_ command: Record) throws -> Change {
        guard reviews.contains(command.id) else { throw CoreError("Refresh the queue before retrying.") }
        let change = try DeliveryAction.retry.change(for: command, in: chat)
        return Change(change.path,"POST",["action":"retry","queue":snapshot])
    }
}

public enum CodeSession {
    static func words(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    private static func name(_ s: String?, _ fallback: String) -> String { (s ?? "").isEmpty ? fallback : s! }

    /// `connection`, else (an older server) `online`.
    public static func connection(_ execution: Record) -> String {
        execution.text("connection", execution.flag("online") ? "online" : "offline")
    }

    public static func connectionLabel(_ connection: String) -> (text: String, tone: CodeTone) {
        switch connection {
        case "online": return ("Connected", .ok)
        case "offline": return ("Device offline", .warn)
        case "updating": return ("Device updating", .warn)
        case "revoked": return ("Device signed out", .error)
        default: return (words(connection), .neutral)
        }
    }

    /// "Linux · Ubuntu 24.04", "Windows 11", "WSL · Ubuntu on DESK-PC" (all self-reported).
    public static func environment(_ env: Record) -> String {
        let kinds = ["linux": "Linux", "windows": "Windows", "wsl": "WSL", "macos": "macOS"]
        let raw = env.text("kind")
        guard let kind = kinds[raw] else { return "Unknown" }
        if raw == "wsl" {
            let host = env.text("hostLabel")
            let place = [env.text("distro"), host.isEmpty ? "" : "on " + host].filter { !$0.isEmpty }.joined(separator: " ")
            return place.isEmpty ? kind : kind + " · " + place
        }
        let os = env.text("os"), nt = "Windows_NT 10.0."
        if raw == "windows" {
            // Windows 11 reports itself as NT 10.0 build 22000 and up
            if os.hasPrefix(nt), let build = Int(os.dropFirst(nt.count).prefix { $0.isASCII && $0.isNumber }) {
                return build >= 22000 ? "Windows 11" : "Windows 10"
            }
            if os.hasPrefix("Windows") { return os }
        }
        let detail = ["windows", "macos"].contains(raw) ? os : env.text("distro")
        return detail.isEmpty ? kind : kind + " · " + detail
    }

    public static func mode(_ mode: String) -> String {
        switch mode {
        case "": return "Not reported"
        case "direct": return "Directly in the folder"
        case "worktree": return "In its own worktree"
        default: return words(mode)
        }
    }

    /// Who holds input control, told to this app; `device` names a terminal's computer.
    public static func controller(_ holder: Record, client: Controller, device: String?) -> String {
        let kind = holder.text("kind")
        if kind.isEmpty { return "No one has control" }
        if client.owns(holder) { return "You have control" }
        let same = client.kind == kind
        switch kind {
        case "web": return same ? "Another browser has control" : "A browser has control"
        case "ios": return same ? "Another iPhone has control" : "The iPhone app has control"
        case "macos": return same ? "Another Mac has control" : "The Mac app has control"
        case "android": return same ? "Another Android device has control" : "The Android app has control"
        case "tui", "cli": return device.map { "Terminal on \($0) has control" } ?? "A terminal has control"
        case "atlas": return "Atlas has control"
        default: return words(kind) + " has control"
        }
    }

    public static func resumeCommand(_ chat: String) -> String { "adastrion code --resume " + chat }

    static func date(_ text: String) -> Date? {
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return full.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// "Last confirmed 5m ago": minutes, hours, then days; a time ahead of this clock is "just now".
    public static func lastConfirmed(_ at: String, now: Date = Date()) -> String {
        guard let time = date(at) else { return "Never confirmed" }
        let seconds = Int(now.timeIntervalSince(time))
        let ago = seconds < 60 ? "just now" : seconds < 3600 ? "\(seconds / 60)m ago" : seconds < 86400 ? "\(seconds / 3600)h ago" : "\(seconds / 86400)d ago"
        return "Last confirmed " + ago
    }

    /// "Waiting · 2 ahead", or "Waiting · next" for the first in line.
    public static func queueChip(_ queue: Record) -> String {
        let ahead = queue.number("ahead") ?? 0
        return ahead >= 1 ? "Waiting · \(ahead) ahead" : "Waiting · next"
    }

    /// What it waits for: the computer's agents, the folder's one or shared slots, or an AI reply slot.
    public static func queueDetail(_ queue: Record, computer: String?, folder: String?) -> String {
        let limit = queue.number("limit") ?? 1, pc = name(computer, "This computer"), place = name(folder, "this folder")
        switch queue.text("kind") {
        case "computer": return "\(pc) runs \(limit) agent\(limit == 1 ? "" : "s") at once"
        case "folder": return limit <= 1 ? "Another session is working in \(place)" : "All \(limit) agents sharing \(place) are busy"
        default: return "Waiting for an AI reply slot (\(limit) at once for your account)"
        }
    }

    /// The banner while this app or the device is not connected; nil while both are.
    public static func reconnectBanner(connected: Bool, connection: String, lastConfirmedAt: String, device: String?, now: Date = Date())
        -> (title: String, detail: String, tone: CodeTone)? {
        let last = lastConfirmed(lastConfirmedAt, now: now), d = name(device, "The device")
        if connection == "revoked" { return ("\(d) was signed out", last + " · this session cannot run anything now", .error) }
        if !connected { return ("Reconnecting to Adastrion…", last, .warn) }
        if connection == "offline" { return ("\(d) is offline", last + " · messages wait until it is back", .warn) }
        if connection == "updating" { return ("\(d) is updating", last + " · messages wait until it is back", .warn) }
        return nil
    }

    /// A Stop as the device answered it (POST /abort's `stop`); nil when the answer has none.
    public static func stopOutcome(_ outcome: String, device: String?) -> (text: String, confirmed: Bool)? {
        let d = name(device, "the device"), upper = name(device, "The device")
        switch outcome {
        case "": return nil
        case "confirmed", "idle": return ("Stopped", true)
        case "unconfirmed": return ("Stop not confirmed: \(upper) did not acknowledge it, so its processes may still run", false)
        case "pending": return ("Stop sent, waiting for \(d) to confirm", false)
        case "offline": return ("\(upper) is offline: it stops when it is back", false)
        default: return ("Stop: " + words(outcome).lowercased(), false)
        }
    }

    /// The copy of a session to decide by: the socket's (the workspace list) or the page's own read, whichever has the
    /// higher controller revision; the read on a tie, since a revoked device, a boot to resume or an unconfirmed stop can
    /// change without the revision. A socket change starts a new read, so a newer one there is read again.
    public static func newer(_ socket: Record?, _ read: Record?) -> Record? {
        guard let socket, let read else { return read ?? socket }
        let a = socket.execution.number("controllerRevision") ?? -1, b = read.execution.number("controllerRevision") ?? -1
        return a > b ? socket : read
    }

    /// Whether Stop is offered: a run, a message on its way, a stop the device has not confirmed, or a history Core cannot
    /// show (so a queued message may be hidden); never for a signed-out device or a work item's run.
    public static func canStop(_ chat: Record, running: Bool, stopUnconfirmed: Bool, historyUnavailable: Bool, rows: [DeliveryRow]) -> Bool {
        let ex = chat.execution
        guard chat.isCode, chat.text("workItemId").isEmpty, connection(ex) != "revoked" else { return false }
        return running || chat.text("status") == "running" || stopUnconfirmed || ex.flag("stopUnconfirmed") || historyUnavailable
            || rows.contains { $0.waiting }
    }

    /// Stop (POST /api/chats/:id/abort): needs no input control, and goes out whatever the device's connection.
    public static func stop(_ chat: Record) throws -> Change {
        guard chat.isCode, UUID(uuidString: chat.id) != nil else { throw CoreError("Select a Code session.") }
        guard chat.text("workItemId").isEmpty else { throw CoreError("This is a work item's run. Use the item card to stop it.") }
        return Change("/api/chats/\(chat.id)/abort", "POST", [:])
    }

    /// Continue on this boot: the session's next work goes to the USB's current, approved boot.
    public static func resumeBoot(_ chat: Record) throws -> Change {
        let ex = chat.execution, boot = ex.object("liveBoot")
        guard chat.isCode, UUID(uuidString: chat.id) != nil, boot.flag("resumeRequired") else {
            throw CoreError("This session does not wait for a new boot.")
        }
        guard UUID(uuidString: boot.text("currentBootId")) != nil, connection(ex) == "online",
              let generation = boot.number("generation"), generation >= 0, let revision = boot.number("revision"), revision >= 0 else {
            throw CoreError("Approve the USB’s current boot and wait for it to connect first.")
        }
        return Change("/api/code/live-boot/sessions/\(chat.id)/resume", "POST",
                      ["bootId": boot.text("currentBootId"), "expectedGeneration": generation, "expectedRevision": revision])
    }

    /// The message Core gives when it keeps no readable history for this session; nil for any other failure.
    public static func historyUnavailable(_ error: Error) -> String? {
        guard let e = error as? CoreError, ["replica_too_large", "replica_unavailable"].contains(e.code) else { return nil }
        return e.message
    }

    public static func receiptLabel(_ command: Record, device: String?) -> String? {
        command.text("state") == "sent" && !command.text("deviceReceiptAt").isEmpty
            ? "Received by \(name(device, "the computer")) · Waiting for the agent" : nil
    }

    /// The delivery list, oldest first (`commands` come newest first): prompts the device has not confirmed with what each
    /// waits for, then every other command not settled yet, failed and in-review ones included. A prompt still on its way
    /// that the history already holds (`confirmed`: its entries' commandIds) is in the transcript instead; one Core moved
    /// to review or failed stays, so its Retry and Dismiss do. Settled and regenerate commands are left out. Retry needs a
    /// device that is not signed out and no new boot waiting to be resumed (`bootWaiting`).
    public static func delivery(_ commands: [Record], confirmed: Set<String>, connection: String, device: String?, folder: String?,
                                bootWaiting: Bool = false) -> [DeliveryRow] {
        let labels = ["saved": "Saved", "preparing": "Preparing", "sent": "Awaiting receipt", "received": "Received", "completed": "Completed",
                      "failed": "Failed", "cancelled": "Cancelled", "recovery": "Needs review"]
        let shown = commands.enumerated().filter { _, c in
            c.text("kind") != "regenerate" && !["completed", "received", "cancelled"].contains(c.text("state"))
                && !(c.text("kind") == "prompt" && confirmed.contains(c.id) && ["saved", "preparing", "sent"].contains(c.text("state")))
        }.map { (at: date($0.element.text("createdAt")) ?? .distantPast, index: $0.offset, command: $0.element) }
            .sorted { $0.at != $1.at ? $0.at < $1.at : $0.index > $1.index }
        let d = name(device, "the device")
        return shown.map { _, _, c in
            let state = c.text("state"), note = c.text("note").trimmingCharacters(in: .whitespacesAndNewlines)
            let receipt = receiptLabel(c, device: device)
            guard c.text("kind") == "prompt", ["saved", "preparing", "sent"].contains(state) else {
                return DeliveryRow(command: c, label: receipt ?? labels[state] ?? words(state),
                                   tone: state == "failed" ? .error : state == "recovery" ? .warn : .neutral,
                                   note: receipt == nil && !note.isEmpty ? note : nil, waiting: false,
                                   retryable: connection != "revoked" && !bootWaiting)
            }
            let queue = c.object("queue")
            let label: String
            if connection == "revoked" { label = "The device was signed out: this message will not be sent" }
            else if !queue.text("kind").isEmpty && state == "saved" { label = queueChip(queue) + " · " + queueDetail(queue, computer: device, folder: folder) }
            else if let receipt { label = receipt }
            else if !note.isEmpty { label = note }
            else if state == "saved" { label = ["offline", "updating"].contains(connection) ? "Waiting for \(d) to come online" : "Queued for \(d)" }
            else if state == "preparing" { label = "Sending to \(d)" }
            else { label = "Sent to \(d) · Awaiting receipt" }
            return DeliveryRow(command: c, label: label, tone: connection == "revoked" ? .error : .neutral, note: nil, waiting: true)
        }
    }

    // ---- changes ----

    /// A changed file's kind, with the path it came from.
    public static func changeLabel(_ change: String, from: String = "") -> String {
        let kinds = ["added": "Added", "modified": "Modified", "deleted": "Deleted", "renamed": "Renamed"]
        return (kinds[change] ?? words(change)) + (from.isEmpty ? "" : " from " + from)
    }

    /// Who changed a file in the session's folder period.
    public static func attribution(_ by: String) -> String {
        let who = ["agent": "By the agent", "mixed": "By the agent and someone else", "uncertain": "Not certain who", "manual": "Not by the agent"]
        return who[by] ?? words(by)
    }

    /// The changes list's heading: this run's (held) or the last one's, how many files, whether it may be incomplete.
    public static func changesHeader(_ changes: Record) -> String {
        let count = changes.records("files").count + (changes.number("more") ?? 0)
        return [changes.flag("held") ? "Changes so far in this run" : "Changes of the last run", "\(count) file\(count == 1 ? "" : "s")",
                changes.flag("complete") ? "" : "the list may be incomplete"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Under a diff's path: its kind and who made it, and its baseline when that is not the period's start.
    public static func diffSummary(_ page: Record) -> String {
        let change = page.text("change")
        var text = change.isEmpty ? "Not changed in this run"
            : [changeLabel(change), page.text("by").isEmpty ? "" : attribution(page.text("by"))].filter { !$0.isEmpty }.joined(separator: " · ")
        if page.text("baseline") == "index" { text += " · compared with the index (its start was not kept)" }
        return text
    }

    /// What a diff page shows instead of lines, if anything.
    public static func diffEmpty(_ page: Record, rows: Int) -> String? {
        if page.flag("binary") { return "A binary file: no diff to show." }
        if page.flag("tooLarge") { return "Too large to compare here." }
        if rows == 0 { return page.text("baseline") == "none" ? "Its start is unknown, so there is nothing to compare with." : "No differences." }
        return nil
    }

    /// A diff page's hunks (GET /api/code/sessions/:id/diff) as numbered rows.
    public static func diffRows(_ hunks: [Record]) -> [DiffRow] {
        var rows: [DiffRow] = []
        for h in hunks {
            var old = h.number("oldStart") ?? 0, new = h.number("newStart") ?? 0
            rows.append(DiffRow(kind: .hunk, text: "@@ -\(old),\(h.number("oldLines") ?? 0) +\(new),\(h.number("newLines") ?? 0) @@", old: nil, new: nil))
            for line in h.strings("lines") {
                let text = String(line.dropFirst())
                switch line.first ?? " " {
                case "+": rows.append(DiffRow(kind: .add, text: text, old: nil, new: new)); new += 1
                case "-": rows.append(DiffRow(kind: .del, text: text, old: old, new: nil)); old += 1
                case "\\": rows.append(DiffRow(kind: .meta, text: line, old: nil, new: nil))
                default: rows.append(DiffRow(kind: .ctx, text: text, old: old, new: new)); old += 1; new += 1
                }
            }
        }
        return rows
    }
}
