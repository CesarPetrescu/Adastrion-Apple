// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ChatLinkTests: XCTestCase {
    let origin = try! Origin("https://chat.example.invalid")
    func testChatAndDraftLinks() throws {
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(try ChatLink("adastrion-code://chat.example.invalid/c/\(id)",origin:origin),.existing(id))
        let link = try ChatLink("https://chat.example.invalid/new?q=A%2BB%20C&model=sample&effort=high",origin:origin)
        XCTAssertEqual(link,.draft(text:"A+B C",model:"sample",effort:"high"))
        XCTAssertEqual(link.options(models:[]),[:])
        XCTAssertEqual(link.options(models:[Record(["id":"sample","thinkingLevels":["low"]])]),["model":"sample"])
        XCTAssertEqual(link.options(models:[Record(["id":"sample","thinkingLevels":["high"]])]),["model":"sample","thinking":"high"])
    }
    func testLinksCannotSwitchAccountOrTriggerCommands() {
        for url in ["https://other.invalid/new?q=x","https://chat.example.invalid:999/new?q=x",
                    "adastrion-code://chat.example.invalid/new?q=x&send=true","https://chat.example.invalid/new?q=a&q=b",
                    "https://chat.example.invalid/new?q=" + String(repeating:"x",count:8000),
                    "https://chat.example.invalid/c/../admin","https://chat.example.invalid/new?q=x#token"] {
            XCTAssertThrowsError(try ChatLink(url,origin:origin))
        }
    }
}
