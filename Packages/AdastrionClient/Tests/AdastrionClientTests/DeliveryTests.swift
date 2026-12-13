// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class DeliveryTests: XCTestCase {
    func testInputEchoDoesNotInvalidateAnAcknowledgment() throws {
        var draft = PromptDraft()
        draft.updateText("Hello", revision: 1)
        let pending = draft.key
        draft.updateText("Hello", revision: 2)
        XCTAssertEqual(pending, draft.key)
        XCTAssertEqual(draft.revision, 1)
        draft.updateText("Hello!", revision: 2)
        XCTAssertNotEqual(pending, draft.key)
        XCTAssertEqual(draft.revision, 1)
        draft.updateText("", revision: 2)
        draft.updateText("A new draft", revision: 3)
        XCTAssertEqual(draft.revision, 3)
    }
}
