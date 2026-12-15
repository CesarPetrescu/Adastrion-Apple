// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class BootAccessTests: XCTestCase {

    func testRevocationAndApproval() throws {
        let media = Record(["id":UUID().uuidString,"revision":3])
        let boot = Record(["id":UUID().uuidString,"state":"pending","mediaId":media.id,"revision":2])
        func approve(_ m:Record,_ ack:Bool = true,_ replace:Bool = false) throws -> Change {
            try BootAccess.approve(boot,media:m,enabled:true,password:"example",accepted:ack,replace:replace)
        }
        XCTAssertThrowsError(try approve(media,false))
        XCTAssertThrowsError(try approve(media.merging(["revokedAt":"earlier"])))
        let old = UUID().uuidString, other = media.merging(["currentBootId":old])
        XCTAssertThrowsError(try approve(other))
        XCTAssertEqual(try approve(other,true,true).body?["replaceBootId"] as? String,old)
        XCTAssertEqual(try approve(media).body?["expectedRevision"] as? Int,2)
        XCTAssertEqual(try BootAccess.revoke(media,media:true).path,"/api/code/live-boot/media/"+media.id+"/revoke")
        XCTAssertNil(try BootAccess.revoke(boot,media:false).body?["password"])
    }
}
