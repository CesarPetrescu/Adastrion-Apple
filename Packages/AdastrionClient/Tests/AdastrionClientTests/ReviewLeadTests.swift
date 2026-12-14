// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

/// The round-4 review leads: a standing Allow kept, rules for every coworker left alone on one coworker's page, a group
/// move with a running chat in it, and an admin screen that stays open on a 403 that is not about the role.
final class ReviewLeadTests: XCTestCase {
    private let device = "3f726ff1-512f-44da-a76c-21715d68d1d2"
    private let profile = "6a1f3c84-9d2e-4b7a-8c11-2f0e5d4b9a77"
    private let other = "9b2e4c1d-7a3f-4e5b-8c6d-1f2a3b4c5d6e"

    // T1: Allow always again on a standing permission is a standing Allow, confirmed, as the web writes it.
    func testStandingAllowIsWrittenAsOneEveryTime() throws {
        let line = Record(["permission": "unprompted_code", "setting": "allow", "standing": true, "revision": 4, "ruleId": other])
        let scope = ["level": "device", "deviceId": device], own = ["profileId": profile]
        XCTAssertTrue(AccessAction.needsConfirmation(line, option: "allowAlways", scope: scope, coworker: own))
        XCTAssertThrowsError(try AccessAction.place(line, scope: scope, coworker: own, option: "allowAlways", confirmed: false).change())
        let again = try AccessAction.place(line, scope: scope, coworker: own, option: "allowAlways", confirmed: true).change()
        XCTAssertEqual(again.body?["standing"] as? Bool, true)
        XCTAssertEqual(again.body?["confirmed"] as? [String], ["computer_unprompted"])
        XCTAssertEqual(again.body?["coworker"] as? [String: String], own)
        // the same rule listed at its place keeps it too
        let listed = Record(["id": other, "permission": "unprompted_code", "policy": "allow", "level": "device", "scopeId": device, "revision": 4,
                             "coworker": ["profileId": profile, "name": "Atlas"]])
        let exception = try AccessAction.exception(listed, option: "allowAlways", confirmed: true).change()
        XCTAssertEqual(exception.body?["standing"] as? Bool, true)
        XCTAssertEqual(exception.body?["coworker"] as? [String: String], own)
        // every coworker's line on the computer: not a standing permission; an Allow already in force goes straight through
        XCTAssertFalse(AccessAction.needsConfirmation(line, option: "allowAlways", scope: scope, coworker: nil))
        XCTAssertNil(try AccessAction.place(line, scope: scope, coworker: nil, option: "allowAlways", confirmed: false).change().body?["standing"])
        // work on your computers is confirmed for every place, a coworker or one computer, not in one project
        let work = Record(["permission": "code_work", "setting": "ask", "revision": 1])
        XCTAssertTrue(AccessAction.needsConfirmation(work, option: "allowAlways", scope: scope))
        XCTAssertFalse(AccessAction.needsConfirmation(work, option: "allowAlways", scope: ["level": "project", "projectId": device]))
    }

    // T2: on one coworker's page, a rule for every coworker is shown, not changed.
    func testRulesForEveryCoworkerAreReadOnlyOnOneCoworkersPage() {
        let shared = Record(["id": other, "permission": "web_content", "level": "project", "scopeId": device, "coworker": NSNull()])
        let own = shared.merging(["coworker": ["profileId": profile, "name": "Atlas"]])
        XCTAssertFalse(AccessAction.editable(shared, onPageOf: profile))
        XCTAssertTrue(AccessAction.editable(own, onPageOf: profile))
        XCTAssertFalse(AccessAction.editable(own, onPageOf: other))
        XCTAssertTrue(AccessAction.editable(shared, onPageOf: nil))
    }

    // T3: a stopped chat sharing its workspace with a running one offers the running choice, and Core's refusal names the chat.
    func testGroupWithARunningChatOffersForceAndNamesTheRefusedChat() throws {
        let stopped = Record(["chatId": device, "chatTitle": "Stopped", "state": "stopped"])
        let rows = [stopped, Record(["chatId": profile, "chatTitle": "Running", "state": "running"])]
        XCTAssertFalse(NodeAction.running(stopped, group: [], sandboxes: rows))
        XCTAssertTrue(NodeAction.running(stopped, group: [Record(["chatId": profile])], sandboxes: rows))
        let refused = Record(["error": "workspace_busy", "message": "This run must finish or be reviewed before it can move.", "chatId": profile])
        XCTAssertThrowsError(try NodeAction.moved(status: 409, reply: refused, sent: [device, profile], titles: [profile: "Running"])) {
            XCTAssertEqual(($0 as? CoreError)?.message, "Running · This run must finish or be reviewed before it can move.")
        }
        XCTAssertEqual(try NodeAction.move(device, to: "node-b", force: true, group: [device, profile]).body?["force"] as? Bool, true)
    }

    // T4: only a 403 that means the role is gone closes the admin screens.
    func testOnlyALostRoleClosesAdmin() {
        let key = CoreError("This key cannot dispatch research.", status: 403, code: "research_scope")
        let role = CoreError("Admins only.", status: 403, code: "forbidden")
        XCTAssertFalse(AdminAction.roleLost(key, now: Record(["isAdmin": true])))
        XCTAssertFalse(AdminAction.roleLost(key, now: nil))
        XCTAssertTrue(AdminAction.roleLost(role, now: Record(["isAdmin": false])))
        XCTAssertTrue(AdminAction.roleLost(role, now: nil))
        XCTAssertFalse(AdminAction.roleLost(role, now: Record(["isAdmin": true])))
        XCTAssertFalse(AdminAction.roleLost(CoreError("Busy.", status: 409), now: nil))
    }
}
