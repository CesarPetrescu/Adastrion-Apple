// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class GroupTests: XCTestCase {
    let room = UUID().uuidString
    let user = UUID().uuidString
    var access: Record { Record(["id":room,"revision":3,"can":["post":true,"pin":true,"archive":true]]) }
    func row(_ n: Int) -> Record {
        Record(["id":UUID().uuidString,"seq":n,"roomId":room,"senderId":user,"senderKind":"person","body":"message"])
    }
    func testReplyAndFileStayInRoom() throws {
        let reply = row(1)
        let file = Record(["id":UUID().uuidString,"roomId":room,"uploaderId":user,"state":"staged"])
        let post = GroupAction.message("Update",reply:reply,file:file,key:"retry")
        let change = try post.change(for:access,account:user)
        XCTAssertEqual(change.body?["replyToId"] as? String,reply.id)
        XCTAssertEqual(change.body?["fileIds"] as? [String],[file.id])
        XCTAssertThrowsError(try post.change(for:access,account:"another"))
        XCTAssertThrowsError(try post.change(for:access.merging(["id":UUID().uuidString]),account:user))
        XCTAssertThrowsError(try post.change(for:access.merging(["can":["post":false]]),account:user))
    }
    func testEditsPinsAndArchiveUseServerRights() throws {
        let message = row(1)
        XCTAssertThrowsError(try GroupAction.delete(message).change(for:access,account:"another"))
        XCTAssertThrowsError(try GroupAction.edit(message," ").change(for:access,account:user))
        XCTAssertEqual(try GroupAction.pin(message).change(for:access,account:user).method,"PUT")
        XCTAssertEqual(try GroupAction.archive.change(for:access,account:user).body?["expectedRevision"] as? Int,3)
        XCTAssertThrowsError(try GroupAction.notifications("bad").change(for:access,account:user))
    }
    func testHistoryRetainsOlderRowsAndRefreshesEdits() throws {
        var feed = GroupFeed()
        let first = row(1), next = row(2)
        try feed.receive(Record(["messages":[next.fields],"hasBefore":true]),in:room)
        XCTAssertTrue(feed.hasBefore)
        try feed.receive(Record(["messages":[first.fields]]),in:room,older:true)
        try feed.receive(Record(["messages":[next.merging(["body":"edited"]).fields],"hasBefore":true]),in:room)
        XCTAssertEqual(feed.messages.map(\.id),[first.id,next.id])
        XCTAssertFalse(feed.hasBefore)
        XCTAssertEqual(feed.messages.last?.text("body"),"edited")
        XCTAssertThrowsError(try feed.receive(Record(["messages":[first.fields]]),in:UUID().uuidString))
    }
}
