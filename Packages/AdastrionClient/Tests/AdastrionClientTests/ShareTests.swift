// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class ShareTests: XCTestCase {
    func testGroupFollowsTheSignersBundleID() {
        XCTAssertEqual(ShareBox.groups(bundleID:"com.adastrion.code.demo.TEAM1234",info:[:]),["group.com.adastrion.code.demo.TEAM1234"])
        XCTAssertEqual(ShareBox.groups(bundleID:"com.adastrion.code.demo.TEAM1234.share",info:[:]),["group.com.adastrion.code.demo.TEAM1234"])
        XCTAssertEqual(ShareBox.groups(bundleID:"com.adastrion.code.demo.share",info:["ALTAppGroups":["group.alt","group.com.adastrion.code.demo"]]),
                       ["group.alt","group.com.adastrion.code.demo"])
    }

    func testOnlyFinishedDropsImport() throws {
        let box = ShareBox(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { box.removeAll() }
        var drop = SharedDrop(text:"https://example.com/trail",chat:"fixture")
        try box.add(Data("1.5 km".utf8),named:"../../Route.txt",to:&drop)
        try box.add(Data("hidden".utf8),named:".profile",to:&drop)
        XCTAssertEqual(drop.files,["0/Route.txt","1/profile"])
        XCTAssertEqual(box.pending(),[])
        try box.finish(drop)
        XCTAssertEqual(box.pending(),[drop])
        let file = try XCTUnwrap(box.url(drop.files[0],in:drop))
        XCTAssertEqual(try String(contentsOf:file,encoding:.utf8),"1.5 km")
        XCTAssertNil(box.url("0/../../x",in:drop))
        XCTAssertNil(box.url("../drop.json",in:drop))
        try box.save(targets:[ShareTarget(id:"fixture",title:"Plan a hike",project:false)])
        XCTAssertEqual(box.targets.map(\.title),["Plan a hike"])
        box.remove(drop)
        XCTAssertEqual(box.pending(),[])
        XCTAssertEqual(box.targets.count,1)
    }
}

final class AlertLedgerTests: XCTestCase {
    private let chat = Record(["id":"c1","title":"Plan a hike","status":"running","creatorId":"me"])

    func testEachItemAlertsOnce() {
        var ledger = AlertLedger(user:"me")
        let question = Record(["key":"question:c1:r1","kind":"question","chatId":"c1","request":["title":"Which trail?"]])
        let save = Record(["key":"library_save:s1","kind":"library_save","reason":"Save report.pdf"])
        XCTAssertEqual(ledger.review(chats:[chat],inbox:[]),[],"the first review only records")
        let waiting = chat.merging(["status":"needs_input"])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question,save]),[
            LocalAlert(id:"chat-c1",title:"Plan a hike",body:ChatNotice.waiting.rawValue,chat:"c1"),
            LocalAlert(id:"inbox-library_save:s1",title:"Library Save",body:"Save report.pdf",chat:nil)])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question,save]),[])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil),[],"an unread Inbox keeps its record")
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question,save]),[])
        let done = chat.merging(["status":"idle","unread":true,"lastMessageAt":"2026-12-13T10:00:00Z"])
        XCTAssertEqual(ledger.review(chats:[done],inbox:[]).map(\.body),[ChatNotice.complete.rawValue])
        XCTAssertEqual(ledger.review(chats:[done],inbox:[]),[])
        XCTAssertEqual(ledger.review(chats:[done.merging(["lastMessageAt":"2026-12-13T11:00:00Z"])],inbox:[]).count,1)
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[]).count,1,"a new question after a reply alerts again")
        let decoded = try? JSONDecoder().decode(AlertLedger.self,from:JSONEncoder().encode(ledger))
        XCTAssertEqual(decoded,ledger)
    }

    func testOnlyYourTopLevelChats() {
        var ledger = AlertLedger(user:"me")
        _ = ledger.review(chats:[],inbox:[])
        let others = [chat.merging(["id":"w","parentChatId":"c1"]), chat.merging(["id":"t","agentTaskId":"task"]),
                      chat.merging(["id":"o","creatorId":"someone"]), chat.merging(["id":"a","execution":["archivedAt":"2026-12-01"]])]
        XCTAssertEqual(ledger.review(chats:others.map { $0.merging(["status":"error"]) },
                                     inbox:[Record(["key":"old","kind":"command","aged":true])]),[])
    }
}
