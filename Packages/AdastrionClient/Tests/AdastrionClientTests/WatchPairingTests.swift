// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class WatchPairingTests: XCTestCase {

    func testCodeAndReview() throws {
        let pair = try WatchPairing("bcdf ghjk")
        XCTAssertEqual(pair.code,"BCDF-GHJK")
        XCTAssertEqual(pair.lookup.path,"/api/watch/lookup")
        XCTAssertThrowsError(try pair.decide(approve:true,confirmed:false))
        XCTAssertEqual(try pair.decide(approve:false,confirmed:false).path,"/api/watch/deny")
        XCTAssertEqual(try pair.decide(approve:true,confirmed:true).body?["code"] as? String,pair.code)
        XCTAssertThrowsError(try WatchPairing("abcd-1234"))
    }
    func testRevoke() throws {
        XCTAssertThrowsError(try WatchPairing.remove("../another"))
        XCTAssertEqual(try WatchPairing.remove(UUID().uuidString).method,"DELETE")
    }
}
