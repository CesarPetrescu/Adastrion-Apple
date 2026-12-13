// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ChatNoticeTests: XCTestCase {
    func testOnlyNewActionableChangesOutsideCurrentChat() {
        let working = Record(["id":"fixture","status":"running","title":"Private text"])
        let waiting = working.merging(["status":"needs_input"])
        XCTAssertEqual(ChatNotice.transition(from:working,to:waiting,selected:nil,quiet:false),.waiting)
        XCTAssertEqual(ChatNotice.transition(from:working,to:working.merging(["status":"idle"]),selected:nil,quiet:false),.complete)
        XCTAssertNil(ChatNotice.transition(from:waiting,to:waiting,selected:nil,quiet:false))
        XCTAssertNil(ChatNotice.transition(from:working,to:waiting,selected:"fixture",quiet:false))
        XCTAssertNil(ChatNotice.transition(from:working,to:waiting,selected:nil,quiet:true))
        XCTAssertNil(ChatNotice.transition(from:nil,to:waiting,selected:nil,quiet:false))
        XCTAssertFalse(ChatNotice.waiting.rawValue.contains("Private text"))
    }
}
