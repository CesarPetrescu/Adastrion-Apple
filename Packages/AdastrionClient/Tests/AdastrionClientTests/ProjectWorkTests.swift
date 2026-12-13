// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ProjectWorkTests: XCTestCase {
    func testBoardColumnsAndControlsFollowTheItem() throws {
        let item = Record(["id":UUID().uuidString,"state":"queued","mode":"write","priority":2,"revision":4,
                           "can":["bump":true,"stop":true,"accept":false]])
        let board = Record(["columns":[["column":"done","items":[["state":"declined"],["state":"done","verified":true]]],
                                       ["column":"queued","items":[item.fields]],["column":"review","items":[]]],
                            "agents":["working":[["profileName":"Ada","number":3]],"next":[]]])
        let sections = Board.sections(board)
        XCTAssertEqual(sections.map(\.id),["offered","queued","working","needs_input","done"])
        XCTAssertEqual(sections.last?.items.count,1)
        XCTAssertEqual(Board.agents(board),"Working: Ada on #3")
        let lane = [item, Record(["id":"b","mode":"write","priority":9]), Record(["id":"c","mode":"read","priority":30])]
        XCTAssertEqual(Board.front(item,in:lane),10)
        XCTAssertNil(Board.front(item.merging(["priority":12]),in:lane),"already ahead of its lane")
        XCTAssertNil(Board.front(item,in:[item, Record(["id":"b","mode":"write","priority":100])]),"no legal priority above 100")
        XCTAssertNil(Board.front(item,in:[item]),"alone in its lane")
        let bump = try BoardAction.front(10).change(for:item)
        XCTAssertEqual(bump.method,"PATCH")
        XCTAssertEqual(bump.body?["expectedRevision"] as? Int,4)
        let stop = try BoardAction.stop.change(for:item,key:"k")
        XCTAssertEqual(stop.path,"/api/work-items/\(item.id)/control")
        XCTAssertEqual(stop.body?["action"] as? String,"stop")
        XCTAssertEqual(stop.body?["requestKey"] as? String,"k")
        XCTAssertThrowsError(try BoardAction.start.change(for:item))
        XCTAssertThrowsError(try BoardAction.answer(" ").change(for:item.merging(["can":["answer":true]])))
        XCTAssertThrowsError(try BoardAction.front(1).change(for:item.merging(["state":"working"])))
        XCTAssertEqual(Board.status(item.merging(["state":"needs_input","needs":"write_approval"])),"Wants to change files")
    }
}
