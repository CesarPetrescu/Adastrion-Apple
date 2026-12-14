// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A Continuous run's Plan: its milestones (`requirements`) and the checks that prove them. The words follow Core's
/// Continuous view contract, so iPhone, Mac, web and Android say the same. A person who controls an open run edits a
/// milestone and approves or dismisses a check the agent suggested; everyone else reads.
public enum ContinuousPlan {
    public enum Tone { case neutral, ok, warn, danger }
    public struct Status: Equatable {
        public let label: String
        public let tone: Tone
    }

    /// Shown after a 409: what the person read may no longer be the plan, so nothing is retried.
    public static let changed = "The run changed. Review the current plan and try again."
    public static let stale = "This milestone changed. Cancel to read the latest text."
    public static let maxMilestone = 1_000

    public static func canEdit(_ run: Record) -> Bool {
        run.flag("canControl") && !["finished","stopping"].contains(run.text("state"))
    }

    /// Why the plan can no longer be changed, or nil while it can.
    public static func closedReason(_ run: Record) -> String? {
        if canEdit(run) { return nil }
        if !run.flag("canControl") { return "You can no longer control this run." }
        return run.text("state") == "stopping" ? "This run is stopping." : "This run has ended."
    }

    // MARK: milestones

    public static func milestonesLine(_ requirements: [Record]) -> String {
        requirements.isEmpty ? "No milestones" : "\(done(requirements)) of \(requirements.count) milestones done"
    }

    /// The compact form: "Plan 1/2", or "Plan" before there are milestones.
    public static func planShort(_ requirements: [Record]) -> String {
        requirements.isEmpty ? "Plan" : "Plan \(done(requirements))/\(requirements.count)"
    }

    public static func milestoneStatus(_ item: Record) -> Status {
        switch item.text("status") {
        case "met": return Status(label:"Done",tone:.ok)
        case "blocked": return Status(label:"Blocked",tone:.danger)
        default: return Status(label:"Open",tone:.neutral)
        }
    }

    // MARK: checks

    /// A check without a status is one the owner set up: it runs like an approved one.
    public static func isEnabled(_ check: Record) -> Bool { ["","approved"].contains(check.text("status")) }
    public static func isSuggested(_ check: Record) -> Bool { check.text("status") == "proposed" }
    /// The last result, or nil before the check ran.
    public static func last(_ check: Record) -> Record? { check.object("last").fields.isEmpty ? nil : check.object("last") }

    public static func checkStatus(_ check: Record) -> Status {
        switch check.text("status") {
        case "proposed": return Status(label:"Suggested",tone:.warn)
        case "dismissed": return Status(label:"Dismissed",tone:.neutral)
        default:
            guard let last = last(check) else { return Status(label:"Not run yet",tone:.neutral) }
            return last.flag("ok") ? Status(label:"Passed",tone:.ok) : Status(label:"Failed",tone:.danger)
        }
    }

    /// "1 of 3 checks passed · 1 failed · 1 suggested", "2 checks not run yet", "1 check suggested", "No checks".
    /// Dismissed checks never count.
    public static func checksLine(_ checks: [Record]) -> String {
        let on = checks.filter(isEnabled), suggested = checks.filter(isSuggested).count
        let failed = on.filter { last($0)?.flag("ok") == false }.count, passed = on.filter { last($0)?.flag("ok") == true }.count
        guard !on.isEmpty else { return suggested > 0 ? "\(count(suggested)) suggested" : "No checks" }
        var parts = [on.contains { last($0) != nil } ? "\(digits(passed)) of \(count(on.count)) passed" : "\(count(on.count)) not run yet"]
        if failed > 0 { parts.append("\(digits(failed)) failed") }
        if suggested > 0 { parts.append("\(digits(suggested)) suggested") }
        return parts.joined(separator:" · ")
    }

    /// Suggested checks first, then the others, dismissed ones last; the server's order within each.
    public static func ordered(_ checks: [Record]) -> [Record] {
        let rank = { (c: Record) in isSuggested(c) ? 0 : c.text("status") == "dismissed" ? 2 : 1 }
        return checks.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    // MARK: helpers

    private static func done(_ requirements: [Record]) -> Int { requirements.filter { $0.text("status") == "met" }.count }
    private static func count(_ n: Int) -> String { digits(n) + (n == 1 ? " check" : " checks") }
    /// Figures group as en-US on every client and locale, as the server writes them.
    static func digits(_ n: Int) -> String {
        let plain = String(n)
        var out = ""
        for (i, c) in plain.enumerated() {
            if i > 0 && (plain.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return out
    }
}

/// A change to a run's Plan (PATCH /api/continuous/:id), sent at the revision the person saw.
public enum ContinuousPlanChange {
    /// `seen` is the milestone's text when the editor opened: if the run's text differs now, nothing is sent.
    case editMilestone(id: String, text: String, seen: String)
    case decideCheck(id: String, approve: Bool)

    public func change(run: Record) throws -> Change {
        guard UUID(uuidString:run.id) != nil, let revision = run.number("revision") else { throw CoreError("Refresh this run and try again.") }
        if let reason = ContinuousPlan.closedReason(run) { throw CoreError(reason) }
        switch self {
        case .editMilestone(let id, let text, let seen):
            guard let item = run.records("requirements").first(where: { $0.id == id }) else { throw CoreError("This milestone is no longer in the plan.") }
            guard item.text("text") == seen else { throw CoreError(ContinuousPlan.stale) }
            let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !value.isEmpty else { throw CoreError("Describe the milestone.") }
            // the server counts UTF-16 units, as JavaScript does
            guard value.utf16.count <= ContinuousPlan.maxMilestone else { throw CoreError("Use up to 1,000 characters.") }
            guard value != seen else { throw CoreError("Change the milestone before saving.") }
            return Change("/api/continuous/" + run.id,"PATCH",["expectedRevision":revision,"editMilestone":["id":id,"text":value]])
        case .decideCheck(let id, let approve):
            guard run.records("checks").contains(where: { $0.id == id && ContinuousPlan.isSuggested($0) }) else {
                throw CoreError("This check is no longer waiting for a decision.")
            }
            return Change("/api/continuous/" + run.id,"PATCH",["expectedRevision":revision,"decideCheck":["id":id,"decision":approve ? "approve" : "dismiss"]])
        }
    }
}
