// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class CoworkerTests: XCTestCase {
    func testCreateSendsScopeAndSaveSendsOnlyChanges() throws {
        var form = CoworkerForm()
        form.name = "  Ada  "
        XCTAssertThrowsError(try form.create())
        form.model = "SmartModel"
        XCTAssertEqual(try form.create().body?["scope"] as? String, "personal")
        form.projectId = "nope"
        XCTAssertThrowsError(try form.create())
        let project = UUID().uuidString
        form.projectId = project
        let made = try form.create()
        XCTAssertEqual([made.path, made.body?["name"] as? String, made.body?["projectId"] as? String], ["/api/agents", "Ada", project])
        let agent = Record(["id": UUID().uuidString, "kind": "specialist", "name": "Ada", "model": "SmartModel", "revision": 3, "canManage": true])
        var edit = CoworkerForm(agent)
        XCTAssertThrowsError(try edit.save(agent), "nothing changed")
        edit.description = "Reviews"
        let patch = try edit.save(agent)
        XCTAssertEqual(patch.method, "PATCH")
        XCTAssertEqual(patch.body?.count, 2)
        XCTAssertEqual(patch.body?["expectedRevision"] as? Int, 3)
        XCTAssertThrowsError(try edit.save(agent.merging(["canManage": false])))
    }

    func testArchiveMuteAndDeleteRules() throws {
        let agent = Record(["id": UUID().uuidString, "kind": "atlas", "revision": 2, "canManage": true])
        XCTAssertEqual(try CoworkerAction.archive(true).change(for: agent).path, "/api/agents/\(agent.id)/archive")
        XCTAssertEqual(try CoworkerAction.mute(true).change(for: agent.merging(["canManage": false])).method, "PUT")
        XCTAssertThrowsError(try CoworkerAction.delete(keepHomes: true, revision: 2).change(for: agent), "Atlas is never deleted")
        let delete = try CoworkerAction.delete(keepHomes: false, revision: 5).change(for: agent.merging(["kind": "specialist"]))
        XCTAssertEqual(delete.query, ["expectedRevision": "5", "homes": "delete"])
    }

    func testAccessChoicesFollowWhatCoreSaves() {
        let decide = AccessChoice.coworker(Record(["permission": "decide", "inherit": ["label": "Use your default: Wait for me"]]))
        XCTAssertFalse(decide.contains { $0.choice.policy == "deny" }, "Core refuses Don't allow for decide")
        XCTAssertEqual(decide.last?.label, "Use your default: Wait for me")
        XCTAssertEqual(decide.last?.choice, AccessChoice("inherit"))
        let post = AccessChoice.coworker(Record(["permission": "room_post"]))
        XCTAssertEqual(post.map(\.choice.policy), ["ask", "allow", "allow", "allow", "deny"])
        XCTAssertEqual(post.map { $0.choice.until ?? "" }, ["", "hour", "today", "forever", ""])
    }
}
