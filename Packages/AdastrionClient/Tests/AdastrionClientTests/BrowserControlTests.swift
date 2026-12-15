// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class BrowserControlTests: XCTestCase {

    func testOwnLease() {
        var c = BrowserControl(chat:"a",browser:"chrome")
        XCTAssertNil(c.input(["kind":"back"]))
        XCTAssertEqual(c.request()?["action"] as? String,"take")
        XCTAssertNil(c.request())
        let grant = Record(["type":"browser.control","chatId":"a","browserId":"chrome","leaseId":"x"])
        c.receive(grant)
        XCTAssertFalse(c.mine)
        c.receive(grant.merging(["expiresAt":"later","chatId":"b"]))
        XCTAssertFalse(c.mine)
        c.receive(grant.merging(["expiresAt":"later"]))
        c.receive(grant)
        XCTAssertNotNil(c.input(["kind":"back"]))
        XCTAssertEqual(c.request()?["action"] as? String,"return")
        XCTAssertNil(c.input(["kind":"back"]))
        c.receive(Record(["type":"browser.control","chatId":"a","paused":true]))
        XCTAssertEqual(c.button,"Resume")
        XCTAssertEqual(c.request()?["action"] as? String,"return")
        c.receive(Record(["type":"browser.control","chatId":"a"]))
        XCTAssertTrue(c.available)
    }
    func testRefusedAndReplaced() {
        var c = BrowserControl(chat:"a",browser:"chrome")
        _ = c.request()
        c.receive(Record(["type":"error","chatId":"a","action":"take"]))
        XCTAssertTrue(c.available)
        c.receive(Record(["type":"browser.control","chatId":"a","leaseId":"1","expiresAt":"later"]))
        c.receive(Record(["type":"browser.control","chatId":"a","leaseId":"2"]))
        XCTAssertFalse(c.mine)
        XCTAssertFalse(c.available)
    }
    func testTouchAndWheel() {
        let p = BrowserControl.pointer(x:0.25,y:0.8,width:1200,height:800)
        XCTAssertEqual(p.map { $0["type"] as? String },["mousePressed","mouseReleased"])
        XCTAssertEqual(p[0]["x"] as? Double,300)
        XCTAssertTrue(BrowserControl.pointer(x:2,y:0,width:500,height:300).isEmpty)
        XCTAssertEqual(BrowserControl.pointer(x:0,y:0,width:500,height:300,scroll:5)[0]["type"] as? String,"mouseWheel")
    }
}
