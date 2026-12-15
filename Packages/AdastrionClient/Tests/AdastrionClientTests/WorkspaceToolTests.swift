// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
final class WorkspaceToolTests: XCTestCase {

    let chat = UUID().uuidString
    func testHandoff() throws {
        let root = try Origin("https://chat.example.org")
        let path = "/workspace/\(chat)/"
        let data = Record(["url":"https://chat.example.org"+path,"origin":"https://work.example.org"])
        let tool = try WorkspaceTool(on:root,chat:chat,response:data,preview:false)
        XCTAssertTrue(tool.permits(URL(string:"https://work.example.org"+path+"?handoff=demo")!))
        XCTAssertFalse(tool.permits(URL(string:"https://evil.example.org"+path)!))
        XCTAssertFalse(tool.permits(URL(string:"https://work.example.org/other/")!))
        XCTAssertThrowsError(try WorkspaceTool(on:root,chat:chat,response:data.merging(["origin":"https://chat.example.org"]),preview:false))
        XCTAssertThrowsError(try WorkspaceTool(on:root,chat:UUID().uuidString,response:data,preview:false))
    }
    func testPreviewAndPower() throws {
        let root = try Origin("https://chat.example.org"), id = UUID().uuidString
        let path = "/preview/\(id)/example/"
        let data = Record(["chatId":chat,"id":id,"entryUrl":"https://chat.example.org"+path,"url":"https://work.example.org"+path])
        let tool = try WorkspaceTool(on:root,chat:chat,response:data,preview:true)
        XCTAssertTrue(tool.permits(URL(string:"https://work.example.org"+path+"index.html")!))
        XCTAssertThrowsError(try WorkspaceTool(on:root,chat:UUID().uuidString,response:data,preview:true))
        XCTAssertEqual(try WorkspaceTool.power(chat:chat,preview:id,minutes:5).path,"/api/previews/\(id)/start")
        XCTAssertEqual(try WorkspaceTool.power(chat:chat,minutes:nil).path,"/api/chats/\(chat)/sandbox/stop")
        XCTAssertThrowsError(try WorkspaceTool.power(chat:chat,minutes:500))
    }
}
