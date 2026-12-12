// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class WorkspaceTests: XCTestCase {
    func testReplyUsesSelectedChangeAndDoesNotTouchOtherDrafts() throws {
        var workspace = DemoWorkspace()
        let otherMessages = workspace.sessions[0].messages
        workspace.sessions[0].draft = "Keep this"
        workspace.sessions[1].draft = "  Suggest a Test\n"
        let target = workspace.sessions[1]
        XCTAssertTrue(workspace.send(in: target.id))
        XCTAssertEqual(workspace.sessions[1].messages.suffix(2).map(\.text),
                       ["Suggest a Test", try XCTUnwrap(target.change).test])
        XCTAssertTrue(workspace.sessions[1].draft.isEmpty)
        XCTAssertEqual(workspace.sessions[0].messages, otherMessages)
        XCTAssertEqual(workspace.sessions[0].draft, "Keep this")
    }

    func testBlankAndMissingSessionsCannotSend() {
        var workspace = DemoWorkspace()
        let id = workspace.startSession()
        workspace.sessions[0].draft = "  \n"
        XCTAssertFalse(workspace.send(in: id))
        XCTAssertFalse(workspace.send(in: UUID()))
        XCTAssertTrue(workspace.sessions[0].messages.isEmpty)
    }

    func testNewSessionHasStableIdentityAndLocalHistory() {
        var workspace = DemoWorkspace()
        let first = workspace.startSession()
        workspace.sessions[0].draft = "Review\nmy code"
        let second = workspace.startSession()
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(workspace.send(in: first))
        XCTAssertEqual(workspace.sessions[1].title, "Review my code")
        XCTAssertTrue(workspace.sessions[0].messages.isEmpty)
        XCTAssertEqual(workspace.sessions[1].messages.count, 2)
        XCTAssertFalse(DemoWorkspace().sessions.contains { $0.id == first })
    }
}
