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

    func testFailedAndSupersededShowUICallsAreMatchedByCallID() {
        let spec: [String:Any] = ["blocks":[["type":"text","text":"Hi"]]]
        let call = { (id: String) -> [String:Any] in ["type":"toolCall","id":id,"name":"show_ui","arguments":spec] }
        let result = { (id: String, error: Bool) in Post(Record(["role":"toolResult","toolCallId":id,"toolName":"show_ui","isError":error,"content":"r"])) }
        let posts = Transcript.settleVisuals([
            Post(Record(["role":"user","timestamp":1,"content":"draw"])),
            Post(Record(["role":"assistant","timestamp":2,"content":[call("bad")]])), result("bad", true),
            Post(Record(["role":"assistant","timestamp":3,"content":[call("good")]])), result("good", false),
            Post(Record(["role":"user","timestamp":4,"content":"again"])),
            Post(Record(["role":"assistant","timestamp":5,"content":[call("lone")]])), result("lone", true),
        ])
        // the refused spec draws nothing, and its error row goes once "good" replaced it in the same turn
        XCTAssertEqual(posts.map(\.id), ["user:1","assistant:2","assistant:3","tool:good","user:4","assistant:5","tool:lone"])
        XCTAssertEqual(posts.map(\.visuals.count), [0,0,1,0,0,0,0])
    }

    func testNumberInputsFollowCoreRulesInsteadOfTrapping() {
        let input = { (fields: [String:Any]) in NumberInput(Record(fields)) }
        XCTAssertNil(input(["kind":"slider","min":10,"max":2,"step":-1,"value":5]))
        XCTAssertNil(input(["kind":"slider","min":0,"max":10,"step":0,"value":5]))
        XCTAssertNil(input(["kind":"slider","min":0,"max":10,"value":11]))
        XCTAssertNil(input(["kind":"slider","value":1]), "a slider needs min and max")
        XCTAssertNil(input(["kind":"stepper","value":"1"]))
        XCTAssertNil(input(["kind":"stepper","value":Double.infinity]))
        XCTAssertNil(input(["kind":"stepper"]), "value is required")
        XCTAssertEqual(input(["kind":"slider","min":0,"max":10,"step":2,"value":4])?.range, 0...10)
        XCTAssertEqual(input(["kind":"stepper","min":1,"value":3])?.step, 1)
    }
}
