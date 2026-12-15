// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class PushSubscriptionTests: XCTestCase {

    func testRegistration() throws {
        let id = UUID().uuidString.lowercased(), p = try PushSubscription(id)
        let change = try p.enable(token:Data(repeating:1,count:32))
        XCTAssertEqual(change.body?["token"] as? String,String(repeating:"01",count:32))
        XCTAssertEqual(change.method,"PUT")
        XCTAssertThrowsError(try p.enable(token:Data()))
        XCTAssertEqual(p.disable.method,"DELETE")
        XCTAssertNil(p.disable.body?["token"])
    }
    func testTapBelongsToCurrentSession() throws {
        let i = UUID().uuidString.lowercased(), id = UUID().uuidString, sub = try PushSubscription(i)
        XCTAssertEqual(sub.target(["installation":i,"chat":id]),id)
        XCTAssertNil(sub.target(["installation":UUID().uuidString,"chat":id]))
        XCTAssertEqual(sub.target(["installation":i,"chat":"../invalid"]),"inbox")
    }
}
