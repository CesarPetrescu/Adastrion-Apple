// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class TransferTests: XCTestCase {
    let source = UUID().uuidString, target = UUID().uuidString
    func testTransfersRequireSeparateTargetsAndCheckedPaths() throws {
        for path in ["../bad","/bad","a/../b","c:\\bad",""] {
            XCTAssertThrowsError(try TransferAction.start(path:path,to:target,name:"ok",key:"test").change(for:source))
        }
        let action = TransferAction.start(path:"results/result.txt",to:target,name:"in/result.txt",key:"test")
        XCTAssertThrowsError(try action.change(for:target))
        XCTAssertEqual(try action.change(for:source).body?["destinationChatId"] as? String,target)
    }
    func testApprovalIsBoundToCurrentBytes() throws {
        let hash = String(repeating:"a",count:64)
        let file = Record(["id":UUID().uuidString,"sourceChatId":source,"sha256":hash,"state":"awaiting_approval"])
        XCTAssertThrowsError(try TransferAction.approve(file).change(for:target))
        XCTAssertThrowsError(try TransferAction.approve(file.merging(["state":"expired"])).change(for:source))
        XCTAssertEqual(try TransferAction.approve(file).change(for:source).body?["sha256"] as? String,hash)
    }
}
