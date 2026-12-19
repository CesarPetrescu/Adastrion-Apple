// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import WatchClient

final class WatchTests:XCTestCase {
    let origin = "https://example.org"
    func testScopedGrant() throws {
        XCTAssertThrowsError(try WatchAPI(origin,cookie:"full-session"))
        XCTAssertThrowsError(try WatchAPI("http://server.test"))
        let a = try WatchAPI(origin)
        XCTAssertThrowsError(try a.request("/api/chats"))
        XCTAssertNil(try a.request("/api/watch/token",body:[:]).value(forHTTPHeaderField:"Cookie"))
        let token = "w."+String(repeating:"0",count:43)
        let b = try WatchAPI(origin,cookie:token)
        XCTAssertThrowsError(try b.request("//other.test/path"))
        XCTAssertEqual(try b.request("/api/chats").value(forHTTPHeaderField:"Cookie"),"ac_session="+token)
    }
    func testHideManagedWork() {
        let id = UUID().uuidString
        XCTAssertTrue(Row(["id":id]).standalone)
        XCTAssertTrue(Row(["id":id,"researchRunId":NSNull()]).standalone)
        XCTAssertFalse(Row(["id":id,"researchRunId":UUID().uuidString]).standalone)
        XCTAssertFalse(Row(["id":id,"execution":["kind":"device"]]).standalone)
        XCTAssertFalse(Row(["id":id,"method":"input","supervision":["state":"agent"]]).answerable)
        XCTAssertTrue(Row(["id":id,"method":"confirm"]).answerable)
        XCTAssertFalse(Row(["destination":"device_code","state":"waiting","reason":"consent"]).canReview)
    }
    func testReviewShowsMaterialOrDefers() {
        let digest = String(repeating:"0",count:64)
        let package: [String:Any] = ["objective":"Review", "acceptance":["Check"],
                                      "sources":[["title":"File","excerpt":"Material"]]]
        var row = Row(["digest":digest,"package":package,"destination":"coordinator"])
        XCTAssertTrue(row.projectReview?.contains("Personal · File") == true)
        XCTAssertTrue(row.projectReview?.contains("Material") == true)
        row.data["destination"] = "device_code"
        XCTAssertNil(row.projectReview)
        row.data["destination"] = "specialist"
        row.data["package"] = ["objective":"Review","attachments":["extra"]]
        XCTAssertNil(row.projectReview)
    }
    func testConversation() {
        XCTAssertEqual(Row(["message":["role":"assistant","content":[["type":"text","text":"Hello"],["type":"thinking","text":"hidden"]]]]).content,"Hello")
        XCTAssertEqual(Row(["message":["role":"tool","content":"hidden"]]).content,"")
    }
}
