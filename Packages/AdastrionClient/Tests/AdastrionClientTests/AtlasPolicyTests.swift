// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class AtlasPolicyTests: XCTestCase {

    let post = Record(["id":UUID().uuidString,"taskId":UUID().uuidString,"digest":"d","state":"pending_approval",
                       "capability":"chat_post","canRemember":[["policy":"allow","level":"project","revision":4,"confirm":["personal"]]]])
    func testRemember() throws {
        let o = try XCTUnwrap(AtlasOffer.choices(post).first)
        XCTAssertTrue(o.detail.contains("personal"))
        let req = try o.changes(post:post,key:"key")[0]
        XCTAssertEqual(req.body?["digest"] as? String,"d")
        XCTAssertEqual(Record(req.body!).object("remember").number("expectedRevision"),4)
        XCTAssertTrue(AtlasOffer.choices(post.merging(["state":"sent"])).isEmpty)
        XCTAssertThrowsError(try o.changes(post:post.merging(["canRemember":[]]),key:"key"))
        XCTAssertTrue(AtlasOffer.choices(post.merging(["canRemember":[["policy":"allow","level":"room","revision":0,"confirm":["unknown"]]]])).isEmpty)
    }
    func testComputerScope() throws {
        let id = UUID().uuidString
        let p = post.merging(["code":["deviceId":id],"capability":"code_work","canRemember":[["policy":"allow","level":"device","revision":2]]])
        let o = try XCTUnwrap(AtlasOffer.choices(p).first)
        let changes = try o.changes(post:p,key:"key")
        XCTAssertEqual(changes.count,2)
        XCTAssertEqual(Record(changes[0].body!).object("scope").text("deviceId"),id)
        XCTAssertNil(changes[1].body?["remember"])
    }
    func testSessionAndExplain() throws {
        let id = UUID().uuidString
        XCTAssertEqual(try AtlasPolicy.explain("code_work",id:id,device:true).query["deviceId"],id)
        XCTAssertThrowsError(try AtlasPolicy.explain("chat_read",id:id,device:true))
        XCTAssertEqual(try AtlasPolicy.write(id:id,policy:"ask",revision:1).body?["expectedRevision"] as? Int,1)
        XCTAssertThrowsError(try AtlasPolicy.write(id:id,policy:"allow",revision:-1))
    }
}
