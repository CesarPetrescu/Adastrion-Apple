// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class SkillTests: XCTestCase {
    func testDraftReviewAndScopedToggle() throws {
        let task = Record(["id": UUID().uuidString, "state": "running"])
        XCTAssertThrowsError(try SkillAction.draft.change(for: task))
        XCTAssertEqual(try SkillAction.draft.change(for: task.merging(["state": "completed"])).path, "/api/agent-tasks/\(task.id)/skill-draft")
        let hash = String(repeating: "a", count: 64)
        let draft = Record(["id": UUID().uuidString, "status": "draft", "revision": hash, "canEdit": true, "canActivate": true, "canDiscard": true])
        XCTAssertEqual(try SkillAction.save("Body").change(for: draft).body?["expectedRevision"] as? String, hash)
        XCTAssertThrowsError(try SkillAction.save(" ").change(for: draft))
        XCTAssertEqual(try SkillAction.activate.change(for: draft).path, "/api/agent-skills/\(draft.id)/activate")
        XCTAssertThrowsError(try SkillAction.enable(true).change(for: draft), "a draft is activated, not toggled")
        let personal = draft.merging(["status": "active"])
        XCTAssertEqual(try SkillAction.enable(false).change(for: personal).path, "/api/agent-skills/\(draft.id)/enabled")
        let project = UUID().uuidString
        let shared = try SkillAction.enable(true).change(for: personal.merging(["projectId": project]))
        XCTAssertEqual([shared.method, shared.path], ["PATCH", "/api/projects/\(project)/skills/\(draft.id)"])
        XCTAssertThrowsError(try SkillAction.enable(true).change(for: personal.merging(["canActivate": false])))
        XCTAssertEqual(try SkillAction.discard.change(for: draft).method, "DELETE")
    }
}
