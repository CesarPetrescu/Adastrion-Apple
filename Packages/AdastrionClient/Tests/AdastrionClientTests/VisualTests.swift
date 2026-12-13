// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class VisualTests: XCTestCase {
    func testShowUIArgumentsBecomeVisuals() {
        let post = Post(Record(["role":"assistant","timestamp":1,"content":[
            ["type":"text","text":"Here"],
            ["type":"toolCall","name":"show_ui","arguments":["title":"Plan","blocks":[["type":"text","text":"Hi"]]]],
            ["type":"toolCall","name":"show_ui","arguments":["blocks":[]]],
            ["type":"toolCall","name":"bash","arguments":["command":"ls"]]]]))
        XCTAssertEqual(post.visuals.count,1)
        XCTAssertEqual(post.visuals.first?.text("title"),"Plan")
        XCTAssertTrue(post.text.contains("› show_ui"))
    }
}
