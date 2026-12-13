// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class RoutineTests: XCTestCase {
    func testRoutineRequiresActivationAndUsesRevision() throws {
        let row = Record(["id":UUID().uuidString,"revision":4,"projectId":"project"])
        let draft = try RoutineAction.draft(name:"Test",prompt:"Test only",schedule:"0 9 * * 1",date:Date(),zone:"UTC").change(for:row)
        XCTAssertEqual(draft.body?["enabled"] as? Bool,false)
        XCTAssertEqual(draft.body?["projectId"] as? String,"project")
        XCTAssertEqual(try RoutineAction.pause.change(for:row).body?["expectedRevision"] as? Int,4)
        XCTAssertEqual(try RoutineAction.delete.change(for:row).query["expectedRevision"],"4")
        XCTAssertThrowsError(try RoutineAction.enable.change(for:row.merging(["action":"code"])))
        XCTAssertThrowsError(try RoutineAction.run("key").change(for:row.merging(["action":"post"])))
    }
}
