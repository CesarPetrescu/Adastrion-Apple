// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ChatCommandTests: XCTestCase {
    let chat = UUID().uuidString
    func testArchiveAndUnarchiveOnlyCode() throws {
        let session = Record(["id":chat,"execution":["kind":"device"]])
        let request = try session.archiveChange()
        XCTAssertEqual(request.method,"PATCH")
        XCTAssertEqual(request.path,"/api/code/sessions/" + chat)
        XCTAssertEqual(request.body?["archived"] as? Bool,true)
        let archived = session.merging(["execution":["kind":"device","archivedAt":"2026-01-01"]])
        XCTAssertEqual(try archived.archiveChange().body?["archived"] as? Bool,false)
        XCTAssertThrowsError(try session.merging(["agentTaskId":chat]).archiveChange())
        XCTAssertThrowsError(try Record(["id":chat]).archiveChange())
    }

    func testGoalsRequireStandaloneChatAndLimits() throws {
        let response = Record(["chat":["id":chat,"mode":"agent"]])
        let start = ChatCommand.start("Review the patch",tokens:1000,turns:3)
        XCTAssertEqual(try start.change(for:response,expected:chat).body?["turnLimit"] as? Int,3)
        XCTAssertThrowsError(try start.change(for:response,expected:UUID().uuidString))
        XCTAssertThrowsError(try ChatCommand.start("Test",tokens:0,turns:1).change(for:response,expected:chat))
        let goal = ["id":UUID().uuidString,"chatId":chat,"status":"active"]
        let current = response.merging(["goal":goal])
        XCTAssertThrowsError(try start.change(for:current,expected:chat))
        XCTAssertEqual(try ChatCommand.pause.change(for:current,expected:chat).body?["goalId"] as? String,goal["id"])
    }

    func testRegenerateUsesServerEntryAndRevision() throws {
        let response = Record(["chat":["id":chat,"historyRevision":4],"regenerate":["entryId":"source","available":true]])
        let command = ChatCommand.regenerate(requestKey:"request")
        let request = try command.change(for:response,expected:chat)
        XCTAssertEqual(request.body?["entryId"] as? String,"source")
        XCTAssertEqual(request.body?["expectedHistoryRevision"] as? Int,4)
        XCTAssertThrowsError(try command.change(for:response.merging(["run":["running":true]]),expected:chat))
        XCTAssertThrowsError(try command.change(for:response.merging(["regenerate":["available":false]]),expected:chat))
    }
}
