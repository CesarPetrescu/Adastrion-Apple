// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One row of "What <coworker> may do" (GET /api/access/coworkers/:id `lines`), set for that coworker only.
public struct AccessChoice: Equatable {
    /// inherit, ask, allow or deny.
    public var policy: String
    /// For allow: hour, today or forever.
    public var until: String?
    public init(_ policy: String, until: String? = nil) { self.policy = policy; self.until = until }

    /// `confirmed`: the confirmation the line names (`confirm`), once the person agreed to it.
    public func change(for line: Record, coworker: String, confirmed: Bool = false) throws -> Change {
        let permission = line.text("permission")
        guard UUID(uuidString: coworker) != nil, !permission.isEmpty, line.fields["applies"] as? Bool != false,
              ["inherit", "ask", "allow", "deny"].contains(policy) else { throw CoreError("This rule is not available here.") }
        let revision = line.number("revision") ?? 0
        var body: [String: Any] = ["permission": permission, "scope": ["level": "coworker"], "coworker": ["profileId": coworker],
                                   "policy": policy, "expectedRevision": revision]
        if policy == "allow" {
            let confirm = line.text("confirm")
            guard confirm.isEmpty || confirmed else { throw CoreError("Confirm this choice first.") }
            if !confirm.isEmpty { body["confirmed"] = [confirm] }
            if let until, ["hour", "today", "forever"].contains(until) {
                body["until"] = until
                if until == "today" { body["timeZone"] = TimeZone.current.identifier }
            }
        }
        // a rule the screen showed is edited by its id; a removed one can be recreated at its old revision
        if revision == 0 || !line.text("ruleId").isEmpty { body["ruleId"] = revision > 0 ? line.text("ruleId") : NSNull() }
        return Change("/api/access/rule", "PUT", body)
    }
}
