// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class RoomSettingsTests: XCTestCase {
    func testRoomChangesNeedPermissionAndRevision() throws {
        let room = Record(["id":UUID().uuidString,"kind":"room","title":"plans","revision":5,
                           "can":["rename":true,"archive":false,"delete":true,"post":true]])
        XCTAssertEqual(RoomChange.slug("  Big Plans!! "),"big-plans")
        let rename = try RoomChange.details(name:"Big Plans",topic:nil).change(for:room)
        XCTAssertEqual(rename.body?["title"] as? String,"big-plans")
        XCTAssertEqual(rename.body?["expectedRevision"] as? Int,5)
        XCTAssertNil(rename.body?["topic"], "an unedited topic is not sent, so it can't overwrite someone else's")
        let both = try RoomChange.details(name:"plans-2",topic:"Q3").change(for:room)
        XCTAssertEqual(both.method,"PATCH")
        XCTAssertEqual(both.body?["title"] as? String,"plans-2")
        XCTAssertEqual(both.body?["topic"] as? String,"Q3")
        XCTAssertEqual(both.body?["expectedRevision"] as? Int,5)
        XCTAssertThrowsError(try RoomChange.details(name:"!!",topic:nil).change(for:room))
        XCTAssertThrowsError(try RoomChange.details(name:nil,topic:nil).change(for:room))
        XCTAssertThrowsError(try RoomChange.archived(true).change(for:room))
        XCTAssertThrowsError(try RoomChange.delete(confirm:"other").change(for:room))
        XCTAssertEqual(try RoomChange.delete(confirm:"plans").change(for:room).body?["confirm"] as? String,"plans")
        let message = Record(["id":UUID().uuidString,"roomId":room.id])
        XCTAssertEqual(try RoomChange.thread(message).change(for:room).path,"/api/room-messages/\(message.id)/thread")
        XCTAssertThrowsError(try RoomChange.thread(message).change(for:room.merging(["kind":"thread"])))
        let agent = Record(["revision":2,"can":["configure":true]])
        let mode = try RoomChange.mode(nil).change(for:room,agent:agent)
        XCTAssertTrue(mode.body?["mode"] is NSNull)
        XCTAssertThrowsError(try RoomChange.mode("answer").change(for:room))
        XCTAssertThrowsError(try RoomChange.pause(false).change(for:room))
        XCTAssertEqual(try RoomChange.pause(true).change(for:room).method,"PUT")
    }
}
