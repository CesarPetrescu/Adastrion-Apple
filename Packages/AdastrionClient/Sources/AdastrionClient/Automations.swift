// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How often a repeating automation runs: a fixed step, a time of day or a cron expression.
public enum Recurrence: Hashable {
    case every(String), hourly(minute: Int), daily(hour: Int, minute: Int), weekdays(hour: Int, minute: Int)
    case weekly(day: Int, hour: Int, minute: Int), custom(String)

    public static let steps = [("*/15 * * * *", "Every 15 minutes"), ("*/30 * * * *", "Every 30 minutes"), ("0 */2 * * *", "Every 2 hours"),
                               ("0 */6 * * *", "Every 6 hours"), ("0 */12 * * *", "Every 12 hours")]

    public var cron: String {
        switch self {
        case .every(let step): return step
        case .hourly(let m): return "\(m) * * * *"
        case .daily(let h, let m): return "\(m) \(h) * * *"
        case .weekdays(let h, let m): return "\(m) \(h) * * 1-5"
        case .weekly(let d, let h, let m): return "\(m) \(h) * * \(d)"
        case .custom(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The choice a saved expression opens as; anything else stays the exact cron.
    public init(cron: String) {
        let parts = cron.split(separator: " ").map(String.init)
        if Self.steps.contains(where: { $0.0 == parts.joined(separator: " ") }) { self = .every(parts.joined(separator: " ")); return }
        guard parts.count == 5, parts[2] == "*", parts[3] == "*", let m = Int(parts[0]), (0...59).contains(m) else { self = .custom(cron); return }
        if parts[1] == "*" && parts[4] == "*" { self = .hourly(minute: m); return }
        guard let h = Int(parts[1]), (0...23).contains(h) else { self = .custom(cron); return }
        switch parts[4] {
        case "*": self = .daily(hour: h, minute: m)
        case "1-5": self = .weekdays(hour: h, minute: m)
        default:
            if let d = Int(parts[4]), (0...6).contains(d) { self = .weekly(day: d, hour: h, minute: m) } else { self = .custom(cron) }
        }
    }
}

/// Core's timestamps: ISO 8601, with fractional seconds (Core's own) or without.
public enum ISOTime {
    public static func date(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        if let date = format.date(from: text) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: text)
    }
}

/// A new or changed automation: one form, one Save (POST /api/automations, PUT /api/automations/:id).
public struct AutomationForm {
    public var name = ""
    public var chatId = ""
    /// cron, once or webhook; the trigger and chat are fixed once saved.
    public var kind = "cron"
    public var prompt = ""
    public var cron = "0 9 * * 1-5"
    /// nil: a saved time that could not be read; Save then asks for one.
    public var runAt: Date? = Date().addingTimeInterval(3600)
    public var timeZone = TimeZone.current.identifier
    public var enabled = true
    /// The zone the time is chosen in (nil: not a zone this device knows).
    public var zone: TimeZone? { TimeZone(identifier: timeZone.trimmingCharacters(in: .whitespaces)) }
    public init() {}
    public init(_ job: Record) {
        name = job.text("name"); chatId = job.text("chatId"); kind = job.text("kind", "cron"); prompt = job.text("prompt")
        cron = job.text("cron", cron); timeZone = job.text("timeZone", timeZone); enabled = job.flag("enabled")
        runAt = kind == "once" ? ISOTime.date(job.text("runAt")) : runAt
    }

    public func change(editing job: Record? = nil) throws -> Change {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, UUID(uuidString: chatId) != nil, ["cron", "once", "webhook"].contains(kind) else {
            throw CoreError("Name the automation and choose its chat.")
        }
        guard kind == "webhook" || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CoreError("Enter the prompt to send.") }
        guard let zone else { throw CoreError("Enter a time zone such as Europe/Bucharest.") }
        var body: [String: Any] = ["name": title, "chatId": chatId, "kind": kind, "prompt": prompt, "timeZone": zone.identifier, "enabled": enabled]
        if kind == "cron" {
            guard cron.split(separator: " ").count == 5 else { throw CoreError("Enter a cron expression: minute, hour, day of month, month, day of week.") }
            body["cron"] = cron
        }
        if kind == "once" {
            guard let runAt else { throw CoreError("Its saved time could not be read. Choose when it runs.") }
            // an edit that leaves the time alone sends the saved instant exactly as Core gave it
            if let job, ISOTime.date(job.text("runAt")) == runAt { body["runAt"] = job.text("runAt") } else {
                guard runAt > Date() else { throw CoreError("Choose a future time.") }
                body["runAt"] = ISO8601DateFormatter().string(from: runAt)
            }
        }
        guard let job else { return Change("/api/automations", "POST", body) }
        guard UUID(uuidString: job.id) != nil, job.flag("canManage") else { throw CoreError("Only its creator or the project owner changes it.") }
        guard job.text("chatId") == chatId, job.text("kind") == kind else { throw CoreError("The chat and trigger stay as saved.") }
        return Change("/api/automations/" + job.id, "PUT", body)
    }
}

public enum AutomationAction {
    case toggle(Bool), run, delete, cancel(Record), newToken

    public func change(for job: Record) throws -> Change {
        guard UUID(uuidString: job.id) != nil, job.flag("canManage") else { throw CoreError("Only its creator or the project owner manages it.") }
        let root = "/api/automations/" + job.id
        switch self {
        case .toggle(let on): return Change(root, "PATCH", ["enabled": on])
        case .run:
            guard !job.text("prompt").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CoreError("This automation has no saved prompt.") }
            return Change(root + "/run")
        case .delete: return Change(root, "DELETE")
        case .cancel(let run):
            guard UUID(uuidString: run.id) != nil, run.text("status") == "queued" else { throw CoreError("Only a queued prompt can be cancelled.") }
            return Change(root + "/runs/" + run.id, "DELETE")
        case .newToken:
            guard job.text("kind") == "webhook" else { throw CoreError("Only a webhook has a token.") }
            return Change(root + "/token")
        }
    }
}
