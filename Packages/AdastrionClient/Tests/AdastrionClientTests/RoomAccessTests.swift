// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class RoomAccessTests: XCTestCase {
    private let room = "3f2b8f5e-8a51-4d0e-9a51-0c1d2e3f4a5b"
    private let later = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))

    /// GET /api/access/rooms/:roomId, trimmed to what the page reads.
    private var view: Record {
        Record(["roomId": room, "title": "#design", "projectId": UUID().uuidString, "projectName": "Bakery", "paused": true, "isOwner": false,
                "mine": [
                    ["permission": "write_files", "setting": "inherit", "revision": 0, "ruleId": NSNull(), "label": "Use project setting (Ask every time)", "applies": true],
                    ["permission": "room_post", "setting": "allow", "expiresAt": later, "revision": 2, "ruleId": "r1", "label": "Allow", "applies": true,
                     "inherit": ["label": "Use the project's rule: set to Ask every time"], "limitedBy": ["kind": "pause", "words": "Paused: asks first"]],
                    ["permission": "web_content", "setting": "ask", "revision": 1, "ruleId": "r2", "label": "Ask every time", "applies": true, "confirm": "web",
                     "answer": ["effective": "ask", "because": "Asking: your rule here"]],
                    ["permission": "future_rule", "setting": "ask", "revision": 0, "label": "Ask every time", "applies": true]],
                "rules": [["id": "r9", "permission": "personal_share", "policy": "deny", "coworker": ["profileId": "p", "name": "Ada"], "revision": 1],
                          ["id": "r8", "permission": "room_post", "policy": "inherit", "coworker": ["profileId": "p", "name": "Ada"], "revision": 3]],
                "owner": ["autonomy": "nobody", "groupChats": "post", "budget": ["unlimited": true, "revision": 1],
                          "limits": ["decide": "ask", "web_content": "deny"], "revision": 4]])
    }

    func testRowsInServerOrderWithOptions() throws {
        XCTAssertEqual(try RoomAccess.path(room), "/api/access/rooms/" + room)
        XCTAssertThrowsError(try RoomAccess.path("design"))
        let lines = RoomAccess.lines(view)
        XCTAssertEqual(lines.map { $0.text("permission") }, ["room_post", "web_content", "write_files", "future_rule"])
        XCTAssertFalse(RoomAccess.editable(lines[3]))
        XCTAssertEqual(lines.map(RoomAccess.option(of:)), ["allowUntil", "ask", "inherit", "ask"])
        let timed = RoomAccess.options(lines[0], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(timed.map(\.value), ["inherit", "ask", "allowHour", "allowToday", "allowUntil", "allowAlways", "deny"])
        XCTAssertEqual(timed[0].label, "Use the project's rule: set to Ask every time")
        XCTAssertTrue(timed[4].label.hasPrefix("Allow until "))
        XCTAssertEqual(RoomAccess.options(lines[2]).map(\.label).first, "Use project setting (Ask every time)")
        XCTAssertEqual(RoomAccess.options(lines[2]).count, 6)
        XCTAssertEqual(RoomAccess.caption(lines[0]), "Paused: asks first")
        XCTAssertEqual(RoomAccess.caption(lines[1]), "Asking: your rule here")
        XCTAssertEqual(RoomAccess.summary(view), "Paused · 2 set here")
    }

    func testRoomRuleBodyCarriesScopeRevisionAndRuleId() throws {
        let lines = RoomAccess.lines(view)
        let ask = try RoomAccess.rule(lines[0], room: room, option: "ask")
        XCTAssertEqual([ask.path, ask.method], ["/api/access/rule", "PUT"])
        XCTAssertEqual(ask.body?["scope"] as? [String: String], ["level": "room", "roomId": room])
        XCTAssertEqual(ask.body?["expectedRevision"] as? Int, 2)
        XCTAssertEqual([ask.body?["permission"] as? String, ask.body?["policy"] as? String, ask.body?["ruleId"] as? String], ["room_post", "ask", "r1"])
        XCTAssertNil(ask.body?["confirmed"])
        // posting and changing files need no confirmation; a new rule is written over no rule (ruleId null)
        let files = try RoomAccess.rule(lines[2], room: room, option: "allowHour", timeZone: TimeZone(identifier: "Europe/Bucharest")!)
        XCTAssertEqual([files.body?["policy"] as? String, files.body?["until"] as? String, files.body?["timeZone"] as? String], ["allow", "hour", "Europe/Bucharest"])
        XCTAssertTrue(files.body?["ruleId"] is NSNull)
        XCTAssertNil(files.body?["confirmed"])
        let always = try RoomAccess.rule(lines[0], room: room, option: "allowAlways")
        XCTAssertEqual(always.body?["until"] as? String, "forever")
        XCTAssertNil(always.body?["timeZone"])
        let back = try RoomAccess.rule(lines[0], room: room, option: "inherit")
        XCTAssertEqual(back.body?["policy"] as? String, "inherit")
        XCTAssertThrowsError(try RoomAccess.rule(lines[0], room: room, option: "allowUntil"))
        XCTAssertThrowsError(try RoomAccess.rule(lines[0], room: "design", option: "ask"))
        XCTAssertThrowsError(try RoomAccess.rule(lines[3], room: room, option: "ask"), "unknown rule stays read only")
        XCTAssertThrowsError(try RoomAccess.rule(lines[0].merging(["applies": false]), room: room, option: "ask"))
    }

    func testAllowConfirmationsPerKind() throws {
        let web = RoomAccess.lines(view)[1]
        XCTAssertTrue(RoomAccess.needsConfirmation(web, option: "allowToday"))
        XCTAssertFalse(RoomAccess.needsConfirmation(web, option: "deny"))
        XCTAssertThrowsError(try RoomAccess.rule(web, room: room, option: "allowToday"))
        let allowed = try RoomAccess.rule(web, room: room, option: "allowToday", confirmed: true)
        XCTAssertEqual(allowed.body?["confirmed"] as? [String], ["web"])
        XCTAssertEqual(allowed.body?["until"] as? String, "today")
        XCTAssertNotNil(allowed.body?["timeZone"])
        // an Allow already in force changes its time without asking again
        XCTAssertFalse(RoomAccess.needsConfirmation(web.merging(["setting": "allow"]), option: "allowAlways"))
        let personal = Record(["permission": "personal_share", "setting": "inherit", "revision": 0, "applies": true])
        XCTAssertEqual(RoomAccess.confirmKind(personal), "personal")
        XCTAssertEqual(try RoomAccess.rule(personal, room: room, option: "allowHour", confirmed: true).body?["confirmed"] as? [String], ["personal"])
        XCTAssertNil(RoomAccess.confirmKind(personal.merging(["permission": "room_post"])))
        XCTAssertNil(RoomAccess.confirmKind(personal.merging(["permission": "write_files"])))
        for (kind, start) in [("web", "Let your agents"), ("personal", "Always bring"), ("unprompted", "Always allow posts"), ("other_project", "Use material")] {
            let words = RoomAccess.warning(kind, room: "#design")
            XCTAssertTrue(words.title.hasPrefix(start), kind)
            XCTAssertFalse(words.message.isEmpty, kind)
        }
        XCTAssertTrue(RoomAccess.warning("personal", room: "#design").message.contains("#design"))
    }

    func testUndoPutsBackWhatWasThereButNeverAnAllow() throws {
        let rule: [String: Any] = ["id": "r1", "permission": "room_post", "policy": "allow", "revision": 3]
        let undo = try XCTUnwrap(RoomAccess.undo(Record(["rule": rule, "previous": ["policy": "ask", "revision": 2]]), room: room))
        XCTAssertEqual([undo.body?["policy"] as? String, undo.body?["ruleId"] as? String, undo.body?["via"] as? String], ["ask", "r1", "undo"])
        XCTAssertEqual(undo.body?["expectedRevision"] as? Int, 3)
        XCTAssertEqual(undo.body?["scope"] as? [String: String], ["level": "room", "roomId": room])
        let fresh = try XCTUnwrap(RoomAccess.undo(Record(["rule": rule, "previous": NSNull()]), room: room))
        XCTAssertEqual(fresh.body?["policy"] as? String, "inherit")
        XCTAssertNil(RoomAccess.undo(Record(["rule": rule, "previous": ["policy": "allow", "revision": 1]]), room: room))
        XCTAssertNil(RoomAccess.undo(Record(["rule": rule, "previous": ["policy": "ask", "revision": 1, "noUndo": true]]), room: room))
        let gone = try XCTUnwrap(RoomAccess.undo(Record(["rule": ["id": "r1", "permission": "room_post", "policy": "inherit", "revision": 0],
                                                         "previous": ["policy": "deny", "revision": 4]]), room: room))
        XCTAssertTrue(gone.body?["ruleId"] is NSNull)
    }

    func testOwnerBlockCoworkerRulesAndErrors() {
        let owner = RoomAccess.ownerRows(view)
        XCTAssertEqual(owner.map(\.label), ["Atlas in group chats", "Fully autonomous agents", "Post here after it read outside content", "When an agent has a question",
                                            "Keep working past the budget"])
        XCTAssertEqual(owner.map(\.value), ["Read and post", "Nobody's", "Never", "Always wait for the member", "Until done"])
        XCTAssertTrue(RoomAccess.ownerAutonomyHelp(view).hasPrefix("Members' agents follow"))
        let rules = RoomAccess.coworkerRules(view)
        XCTAssertEqual(rules.map(\.id), ["r9"])
        XCTAssertEqual(RoomAccess.ruleRow(rules[0]).title, "Ada · Use your personal material here")
        XCTAssertEqual(RoomAccess.ruleRow(rules[0]).value, "Don't allow")
        XCTAssertEqual(RoomAccess.words(CoreError("x", status: 409, code: "stale_revision")), "This setting changed. It was reloaded: choose again.")
        XCTAssertEqual(RoomAccess.words(CoreError("Too many changes to Access. Try again in a minute.", status: 429, code: "rate_limited")),
                       "Too many changes to Access. Try again in a minute.")
    }
}
