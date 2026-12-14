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
        let owner = SignIn(origin:"https://chat.example",account:"me",client:"c1")
        try box.save(targets:[ShareTarget(id:"fixture",title:"Plan a hike",project:false)],owner:owner)
        XCTAssertEqual(box.targets,ShareTargets(owner:owner,targets:[ShareTarget(id:"fixture",title:"Plan a hike",project:false)]))
        box.remove(drop)
        XCTAssertEqual(box.pending(),[])
        XCTAssertEqual(box.targets?.targets.count,1)
    }

    /// Sign-out deletes the drops and target list this box made, and nothing else that shares its folder.
    func testSignOutRemovesOnlyWhatTheBoxMade() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:support) }
        let box = ShareBox.local(support:support,bundleID:"com.adastrion.code.demo")
        XCTAssertEqual(box.root.path,support.path + "/com.adastrion.code.demo/Shares")
        let owner = SignIn(origin:"https://chat.example",account:"me",client:"c1")
        var done = SharedDrop(text:"Trail",owner:owner)
        try box.add(Data("1.5 km".utf8),named:"Route.txt",to:&done)
        try box.finish(done)
        var partial = SharedDrop()
        try box.add(Data("half".utf8),named:"Half.txt",to:&partial)
        try box.save(targets:[],owner:owner)
        XCTAssertEqual(box.pending(),[done])
        // Someone else's: a plain folder, a file, a UUID-named folder with other contents, and the old generic folder.
        let foreign = [box.root.appendingPathComponent("Notes"),box.root.appendingPathComponent(UUID().uuidString),
                       support.appendingPathComponent("Shared")]
        for folder in foreign {
            try fm.createDirectory(at:folder.appendingPathComponent("0"),withIntermediateDirectories:true)
            try Data("keep".utf8).write(to:folder.appendingPathComponent("0/a"))
            try Data("keep".utf8).write(to:folder.appendingPathComponent("0/b"))
        }
        try Data("keep".utf8).write(to:box.root.appendingPathComponent("readme.txt"))
        box.removeAll()
        XCTAssertEqual(box.pending(),[])
        XCTAssertNil(box.targets)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath:box.root.path)),Set(["Notes","readme.txt",foreign[1].lastPathComponent]))
        for folder in foreign { XCTAssertTrue(fm.fileExists(atPath:folder.appendingPathComponent("0/b").path)) }
        var stray = SharedDrop()
        stray.id = try XCTUnwrap(UUID(uuidString:foreign[1].lastPathComponent))
        box.remove(stray)
        XCTAssertTrue(fm.fileExists(atPath:foreign[1].path))
        let decoded = try JSONDecoder().decode(SharedDrop.self,from:JSONEncoder().encode(done))
        XCTAssertEqual(decoded.owner,owner)
    }

    /// Pending shares go only to their own account. Nobody's (opened before sign-in, or from build 7) wait for the
    /// owner to assign them; an expired sign-in's stay with the same account.
    func testDropsGoOnlyToTheirAccount() throws {
        let me = SignIn(origin:"https://chat.example",account:"me",client:"new")
        let before = SignIn(origin:"https://chat.example",account:"me",client:"old")
        XCTAssertEqual(SharedDrop(owner:me).claim(by:me),.mine)
        XCTAssertEqual(SharedDrop(owner:before).claim(by:me),.mine)
        XCTAssertEqual(SharedDrop().claim(by:me),.ask)
        XCTAssertEqual(SharedDrop(owner:SignIn(origin:"https://chat.example",account:"you",client:"new")).claim(by:me),.gone)
        XCTAssertEqual(SharedDrop(owner:SignIn(origin:"https://other.example",account:"me",client:"new")).claim(by:me),.gone)
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","created":0,"text":"Trail","files":[],"chat":"c1"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(SharedDrop.self,from:legacy).claim(by:me),.ask,"a build 7 manifest")
        XCTAssertTrue(me.sameAccount("https://chat.example me"),"build 7's saved owner")
        XCTAssertTrue(me.sameAccount(before.key))
        XCTAssertFalse(me.sameAccount("https://chat.example mesa"))
        XCTAssertFalse(me.sameAccount(SignIn(origin:"https://chat.example",account:"meet",client:"x").key))
        XCTAssertEqual(SignIn(key:before.key),before,"a file opened while the saved sign-in restores is its account's")
        XCTAssertNil(SignIn(key:"https://chat.example me"))
        let box = ShareBox(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at:box.root) }
        var drop = SharedDrop(text:"Trail",owner:before)
        try box.add(Data("1.5 km".utf8),named:"Route.txt",to:&drop)
        try box.finish(drop)
        try box.save(targets:[],owner:before)
        box.removeTargets()
        XCTAssertNil(box.targets,"an expired session's share sheet takes nothing")
        XCTAssertEqual(box.pending(),[drop],"and keeps what was shared")
    }

    /// Signed out, a file opened is the saved account's only while its credentials restore; after that, nobody's.
    func testAnOpenedFileIsTheRestoringAccountsOnly() {
        let a = SignIn(origin:"https://chat.example",account:"me",client:"c1")
        let b = SignIn(origin:"https://chat.example",account:"you",client:"c2")
        XCTAssertEqual(SignIn.opener(signedIn:b,saved:a.key,keptClient:"c1"),b)
        XCTAssertEqual(SignIn.opener(signedIn:nil,saved:a.key,keptClient:"c1"),a,"opened while A's sign-in restores")
        XCTAssertNil(SignIn.opener(signedIn:nil,saved:a.key,keptClient:nil),"A's session ended: the next sign-in is asked")
        XCTAssertNil(SignIn.opener(signedIn:nil,saved:a.key,keptClient:"c3"))
        XCTAssertNil(SignIn.opener(signedIn:nil,saved:nil,keptClient:"c1"))
        XCTAssertNil(SignIn.opener(signedIn:nil,saved:"https://chat.example me",keptClient:"c1"))
        XCTAssertEqual(SharedDrop(owner:SignIn.opener(signedIn:nil,saved:a.key,keptClient:nil)).claim(by:a),.ask)
    }

    /// Another account's sign-in clears the last one's drops, never a file opened with no owner, finished or still
    /// being copied: the next owner is asked about it.
    func testSignOutKeepsFilesNobodyOwns() throws {
        let fm = FileManager.default
        let box = ShareBox(root:fm.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? fm.removeItem(at:box.root) }
        let a = SignIn(origin:"https://chat.example",account:"me",client:"c1")
        var theirs = SharedDrop(text:"Trail",owner:a)
        try box.add(Data("1.5 km".utf8),named:"Route.txt",to:&theirs)
        try box.finish(theirs)
        var half = SharedDrop(owner:a)
        try box.add(Data("half".utf8),named:"Half.txt",to:&half)
        var nobody = SharedDrop()
        nobody.unowned = true
        try box.add(Data("private".utf8),named:"Notes.txt",to:&nobody)
        try box.finish(nobody)
        var copying = SharedDrop()
        copying.unowned = true
        try box.add(Data("scan".utf8),named:"Scan.txt",to:&copying)
        try box.save(targets:[],owner:a)
        box.removeAll(copying:[copying.id])
        XCTAssertEqual(box.pending(),[nobody])
        XCTAssertNil(box.targets)
        XCTAssertFalse(fm.fileExists(atPath:box.root.appendingPathComponent(half.id.uuidString).path))
        try box.finish(copying)
        XCTAssertEqual(box.pending(),[nobody,copying].sorted { $0.created < $1.created })
        let b = SignIn(origin:"https://chat.example",account:"you",client:"c2")
        XCTAssertEqual(box.pending().map { $0.claim(by:b) },[.ask,.ask])
        XCTAssertEqual(try String(contentsOf:XCTUnwrap(box.url(copying.files[0],in:copying)),encoding:.utf8),"scan")
    }

    /// A build 7 share has no owner and no unowned mark: it is build 7's saved account's, so another account's
    /// sign-in removes it, while a file opened signed out on this build stays for that account to be asked.
    func testAnotherAccountRemovesBuild7Shares() throws {
        let fm = FileManager.default
        let box = ShareBox(root:fm.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? fm.removeItem(at:box.root) }
        let id = UUID()
        try fm.createDirectory(at:box.root.appendingPathComponent(id.uuidString),withIntermediateDirectories:true)
        try Data(#"{"id":"\#(id.uuidString)","created":0,"text":"A's private note","files":[],"chat":"c1"}"#.utf8)
            .write(to:box.root.appendingPathComponent(id.uuidString + "/drop.json"))
        // a stray file the box did not make: the folder stays, but its drop must still go from the list
        try Data().write(to:box.root.appendingPathComponent(id.uuidString + "/.DS_Store"))
        var opened = SharedDrop()
        opened.unowned = true
        try box.add(Data("scan".utf8),named:"Scan.txt",to:&opened)
        try box.finish(opened)
        XCTAssertEqual(box.pending().map(\.id),[id,opened.id])
        XCTAssertNil(box.pending()[0].unowned)
        box.removeAll()
        XCTAssertEqual(box.pending(),[opened])
        XCTAssertEqual(opened.claim(by:SignIn(origin:"https://chat.example",account:"you",client:"c2")),.ask)
    }

    /// Signed without an App Group, or with one it can't write: no shared box, so the share sheet says so and the
    /// app uses a folder of its own.
    func testNoAppGroupMeansNoSharedBox() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        try fm.createDirectory(at:temp,withIntermediateDirectories:true)
        XCTAssertNil(ShareBox.group(bundleID:"com.adastrion.code.share",info:[:]) { _ in nil })
        let file = temp.appendingPathComponent("not-a-folder")
        try Data().write(to:file)
        XCTAssertNil(ShareBox.group(bundleID:"com.adastrion.code.share",info:[:]) { _ in file },"a group folder it can't write")
        var asked: [String] = []
        let box = try XCTUnwrap(ShareBox.group(bundleID:"com.adastrion.code.share",info:["ALTAppGroups":["group.alt"]]) { id in
            asked.append(id)
            return id == "group.com.adastrion.code" ? temp : nil
        })
        XCTAssertEqual(asked,["group.alt","group.com.adastrion.code"])
        XCTAssertEqual(box.root.path,temp.appendingPathComponent("Shared").path)
        XCTAssertTrue(fm.fileExists(atPath:box.root.path))
    }

    func testOnlyTheInboxCopyIsDeleted() {
        let documents = URL(fileURLWithPath:"/var/mobile/Containers/Data/Application/X/Documents")
        XCTAssertTrue(ShareBox.inboxCopy(documents.appendingPathComponent("Inbox/Report.pdf"),documents:documents))
        XCTAssertFalse(ShareBox.inboxCopy(URL(fileURLWithPath:"/var/mobile/Downloads/Inbox/Report.pdf"),documents:documents))
        XCTAssertFalse(ShareBox.inboxCopy(documents.appendingPathComponent("Inbox/Sub/Report.pdf"),documents:documents))
        XCTAssertFalse(ShareBox.inboxCopy(documents.appendingPathComponent("Inbox/../Report.pdf"),documents:documents))
    }
}

final class AlertLedgerTests: XCTestCase {
    private let chat = Record(["id":"c1","title":"Plan a hike","status":"running","creatorId":"me"])
    private let owner = SignIn(origin:"https://chat.example",account:"me",client:"c1")

    func testEachItemAlertsOnce() {
        var ledger = AlertLedger(owner:owner)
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

    private func question(_ id: String, opened: TimeInterval) -> Record {
        Record(["key":"question:c1:" + id,"kind":"question","chatId":"c1","request":["title":"Q " + id],
                "createdAt":ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:opened))])
    }
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970:seconds) }

    /// One question, one alert, matched by its request key: whether the chat list or the Inbox saw it first.
    func testAQuestionAlertsOnceAcrossPartialReads() {
        var ledger = AlertLedger(owner:owner)
        let waiting = chat.merging(["status":"needs_input"])
        _ = ledger.review(chats:[chat],inbox:[],at:at(0))
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil,at:at(60)).count,1,"the Inbox is down: the chat list alerts")
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r1",opened:30)],at:at(120)),[],"the question that already alerted")
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r2",opened:150)],at:at(180)).map(\.body),["Q r2"],"a later question alerts")
        // Answered elsewhere and asked again before the next check, while the Inbox was down for the first.
        _ = ledger.review(chats:[chat],inbox:[],at:at(200))
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil,at:at(300)).count,1)
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r4",opened:350)],at:at(400)).map(\.body),["Q r4"])
        // The Inbox listed the question before the chat list caught up.
        _ = ledger.review(chats:[chat],inbox:[],at:at(500))
        XCTAssertEqual(ledger.review(chats:[chat],inbox:[question("r5",opened:510)],at:at(520)).map(\.body),["Q r5"])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r5",opened:510)],at:at(600)),[])
        XCTAssertEqual(ledger.review(chats:[chat],inbox:[question("r6",opened:610)],at:at(620)).count,1)
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil,at:at(700)),[],"and when the Inbox is down at that check")
    }

    /// The Inbox's first read after the chat list alerted: the question that alerted stays quiet, a later one alerts.
    func testALaterQuestionAlertsOnTheInboxsFirstRead() {
        let waiting = chat.merging(["status":"needs_input"])
        var ledger = AlertLedger(owner:owner)
        _ = ledger.review(chats:[chat],inbox:nil,at:at(0))
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil,at:at(60)).count,1)
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r2",opened:90)],at:at(120)).map(\.body),["Q r2"])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r2",opened:90)],at:at(180)),[])
        var same = AlertLedger(owner:owner)
        _ = same.review(chats:[chat],inbox:nil,at:at(0))
        _ = same.review(chats:[waiting],inbox:nil,at:at(60))
        XCTAssertEqual(same.review(chats:[waiting],inbox:[question("r1",opened:30)],at:at(120)),[])
    }

    /// A chat the app showed recovering alerts when it fails or asks again; chats it didn't show keep what was known.
    func testAShownRecoveryAlertsAgain() {
        let other = chat.merging(["id":"c2"])
        var ledger = AlertLedger(owner:owner)
        _ = ledger.review(chats:[chat,other],inbox:[])
        let failed = [chat.merging(["status":"error"]),other.merging(["status":"error"])]
        XCTAssertEqual(ledger.review(chats:failed,inbox:[]).count,2)
        ledger.saw(chats:[chat.merging(["status":"running"])])
        XCTAssertEqual(ledger.review(chats:failed,inbox:[]).map(\.chat),["c1"],"c2 wasn't shown: still known")
        let waiting = chat.merging(["status":"needs_input"])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:[question("r1",opened:Date().timeIntervalSince1970)]).count,1)
        ledger.saw(chats:[chat.merging(["status":"running"])])
        XCTAssertEqual(ledger.review(chats:[waiting],inbox:nil).count,1,"asked again while the Inbox is down")
    }

    /// A row older than the last background check (a list loaded before it, shown offline) doesn't rearm its alert.
    func testAnOlderShownRowDoesNotRearm() {
        var ledger = AlertLedger(owner:owner)
        _ = ledger.review(chats:[chat],inbox:[])
        let failed = [chat.merging(["status":"error"])]
        let check = Date()
        XCTAssertEqual(ledger.review(chats:failed,inbox:[],at:check).count,1)
        let stale = chat.merging(["updatedAt":ISO8601DateFormatter().string(from:check.addingTimeInterval(-60))])
        ledger.saw(chats:[stale])
        XCTAssertEqual(ledger.review(chats:failed,inbox:[]),[],"the offline row predates the alert")
        let recovered = chat.merging(["updatedAt":ISO8601DateFormatter().string(from:Date().addingTimeInterval(60))])
        ledger.saw(chats:[recovered])
        XCTAssertEqual(ledger.review(chats:failed,inbox:[]).count,1,"a newer recovery alerts again")
    }

    /// Alerts build 7 had on stay on for that account after the upgrade, and its first check posts nothing from before.
    func testBuild7AlertsStayOnSilently() throws {
        let stored = Data(#"{"user":"me","chats":["c1:needs_input"],"inbox":["question:c1:r1"]}"#.utf8)
        let saved = "https://chat.example me"
        XCTAssertNil(AlertLedger.upgrade(stored,saved:saved,to:SignIn(origin:"https://chat.example",account:"you",client:"c1")))
        XCTAssertNil(AlertLedger.upgrade(stored,saved:"https://other.example me",to:owner))
        XCTAssertNil(AlertLedger.upgrade(nil,saved:saved,to:owner))
        XCTAssertNil(AlertLedger.upgrade(try JSONEncoder().encode(AlertLedger(owner:owner)),saved:saved,to:owner),"already current")
        var ledger = try XCTUnwrap(AlertLedger.upgrade(stored,saved:saved,to:owner))
        XCTAssertEqual(ledger.owner,owner)
        let failed = chat.merging(["status":"error"])
        let done = chat.merging(["id":"c2","status":"idle","unread":true,"lastMessageAt":"2026-12-13T10:00:00Z"])
        XCTAssertEqual(ledger.review(chats:[failed,done],inbox:[question("r2",opened:0)],at:at(60)),[],"nothing from before")
        XCTAssertEqual(ledger.review(chats:[failed,done,chat.merging(["id":"c3","status":"error"])],inbox:[question("r2",opened:0)],at:at(120)).map(\.chat),["c3"])
    }

    /// The silent first check records coworkers' chats even when their mutes couldn't be read, so a later complete
    /// check doesn't alert what was already there (after enabling, or after the build 7 upgrade).
    func testTheBaselineRecordsCoworkerChatsWithoutMutes() throws {
        let home = chat.merging(["id":"c2","status":"error","agentProfileId":"p1"])
        var ledger = try XCTUnwrap(AlertLedger.upgrade(Data(#"{"user":"me"}"#.utf8),saved:"https://chat.example me",to:owner))
        XCTAssertEqual(ledger.review(chats:[home],inbox:nil,silenced:nil),[])
        XCTAssertEqual(ledger.review(chats:[home],inbox:[],silenced:[]),[],"already there before the upgrade")
        XCTAssertEqual(ledger.review(chats:[home,chat.merging(["id":"c3","status":"error","agentProfileId":"p1"])],inbox:[],silenced:[]).map(\.chat),["c3"])
    }

    /// Leaving the screen records what the app showed and forgets nothing, however little had loaded.
    func testALeavingSnapshotOnlyAdds() {
        var ledger = AlertLedger(owner:owner)
        let done = chat.merging(["status":"idle","unread":true,"lastMessageAt":"2026-12-13T10:00:00Z"])
        _ = ledger.review(chats:[done],inbox:[])
        ledger.saw(chats:[])
        XCTAssertEqual(ledger.review(chats:[done],inbox:[]),[],"an empty snapshot replays nothing")
        let failed = chat.merging(["id":"c2","status":"error"])
        ledger.saw(chats:[done,failed])
        XCTAssertEqual(ledger.review(chats:[done,failed],inbox:[]),[],"what the app showed counts as seen")
    }

    /// Without the coworker list, a coworker's own chat waits for a check that knows its mutes.
    func testUnknownMutesHoldCoworkerChats() {
        let home = chat.merging(["id":"c2","status":"error","agentProfileId":"p1"])
        var muted = AlertLedger(owner:owner)
        _ = muted.review(chats:[],inbox:[])
        XCTAssertEqual(muted.review(chats:[home],inbox:nil,silenced:nil),[])
        XCTAssertEqual(muted.review(chats:[home],inbox:[],silenced:["p1"]),[])
        XCTAssertEqual(muted.review(chats:[home],inbox:nil,silenced:nil),[],"what was known stays known")
        XCTAssertEqual(muted.review(chats:[home],inbox:[],silenced:[]),[])
        var unmuted = AlertLedger(owner:owner)
        _ = unmuted.review(chats:[],inbox:[])
        XCTAssertEqual(unmuted.review(chats:[home],inbox:nil,silenced:nil),[])
        XCTAssertEqual(unmuted.review(chats:[home],inbox:[],silenced:[]).count,1)
    }

    /// Muted or archived coworkers alert nothing, as Core's own notices skip them.
    func testMutedCoworkersStayQuiet() {
        var ledger = AlertLedger(owner:owner)
        _ = ledger.review(chats:[],inbox:[])
        let task = Record(["key":"task:t1","kind":"task","taskId":"t1","profileId":"muted","reason":"Finished"])
        let home = chat.merging(["id":"c2","status":"error","agentProfileId":"muted"])
        XCTAssertEqual(ledger.review(chats:[home],inbox:[task],silenced:["muted"]),[])
        XCTAssertEqual(ledger.review(chats:[home],inbox:[task]),[],"recorded while muted, so unmuting doesn't replay it")
        XCTAssertEqual(ledger.review(chats:[home],inbox:[task,task.merging(["key":"task:t2"])]).count,1)
    }

    func testOnlyYourTopLevelChats() {
        var ledger = AlertLedger(owner:owner)
        _ = ledger.review(chats:[],inbox:[])
        let others = [chat.merging(["id":"w","parentChatId":"c1"]), chat.merging(["id":"t","agentTaskId":"task"]),
                      chat.merging(["id":"o","creatorId":"someone"]), chat.merging(["id":"a","execution":["archivedAt":"2026-12-01"]])]
        XCTAssertEqual(ledger.review(chats:others.map { $0.merging(["status":"error"]) },
                                     inbox:[Record(["key":"old","kind":"command","aged":true])]),[])
    }
}
