// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class TeamActionTests: XCTestCase {
    func testDelegationNeverInheritsAppControlOrFallsBack() throws {
        let atlas = Record(["id":UUID().uuidString,"kind":"atlas","state":"active"])
        let folder = Record(["id":"folder","deviceId":"host","appControl":true])
        let device = Record(["id":"host","online":true])
        var draft = Assignment()
        draft.objective = "Review"
        draft.destination = "device_code"
        draft.folder = folder.id
        XCTAssertThrowsError(try draft.change(for:atlas,folders:[folder],computers:[device]))
        let approved = folder.merging(["atlasDelegation":true])
        XCTAssertThrowsError(try draft.change(for:atlas,folders:[approved],computers:[]))
        XCTAssertThrowsError(try draft.change(for:atlas.merging(["kind":"specialist"]),folders:[approved],computers:[device]))
        let request = try draft.change(for:atlas,folders:[approved],computers:[device])
        XCTAssertEqual(request.body?["requestKey"] as? String,draft.requestID)
        XCTAssertEqual((request.body?["target"] as? [String:String])?["mode"],"worktree")
        XCTAssertEqual(request.body?["destination"] as? String,"device_code")
    }
    func testControlRequiresCurrentRevision() throws {
        let task = Record(["id":UUID().uuidString])
        XCTAssertThrowsError(try WorkAction.stop.change(for:task,key:"one"))
        let stop = try WorkAction.stop.change(for:task.merging(["revision":3]),key:"one")
        XCTAssertEqual(stop.body?["expectedRevision"] as? Int,3)
        XCTAssertEqual(stop.body?["requestKey"] as? String,"one")
    }
}
