// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class WorkerTests: XCTestCase {
    let chat = UUID().uuidString
    let child = UUID().uuidString

    func testReadChecksFromVerifierOnly() throws {
        let worker = Record(["rootChatId":chat,"chatId":child,"verification":true])
        let request = try WorkerAction.checks.change(for:worker)
        XCTAssertEqual(request.path,"/api/chats/" + child + "/verification-checks")
        XCTAssertEqual(request.method,"GET")
        XCTAssertThrowsError(try WorkerAction.checks.change(for:worker.merging(["verification":false])))
        XCTAssertThrowsError(try WorkerAction.changes.change(for:worker))
    }

    func testDirectionUsesWorkerRevisionAndRetryKey() throws {
        let message = WorkerAction.send(" Check folders ",kind:"direction",key:"one")
        let worker = Record(["chatId":child,"status":"running"])
        XCTAssertThrowsError(try message.change(for:worker))
        let request = try message.change(for:worker.merging(["taskRevision":7]))
        XCTAssertEqual(request.body?["expectedRevision"] as? Int,7)
        XCTAssertEqual(request.body?["requestKey"] as? String,"one")
        XCTAssertEqual(request.body?["text"] as? String,"Check folders")
        XCTAssertThrowsError(try WorkerAction.control(resume:true).change(for:worker))
        XCTAssertEqual(try WorkerAction.control(resume:false).change(for:worker).body?["action"] as? String,"stop")
    }
}
