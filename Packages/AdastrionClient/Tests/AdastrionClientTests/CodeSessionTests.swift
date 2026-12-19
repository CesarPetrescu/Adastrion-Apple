// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class CodeSessionTests: XCTestCase {
    private let chatID = UUID().uuidString, deviceID = UUID().uuidString, folderID = UUID().uuidString
    private let me = Controller(kind: "ios", id: "phone-1")

    private func record(_ json: String) throws -> Record { try Record(data: Data(json.utf8)) }

    private func chat(_ execution: String) throws -> Record {
        try record(#"{"id":"\#(chatID)","title":"Fix tests","execution":{"kind":"device","deviceId":"\#(deviceID)","workspaceId":"\#(folderID)",\#(execution)}}"#)
    }

    private func names(revoked: Bool = false) throws -> CodeNames {
        CodeNames(try record(#"""
        {"devices":[{"id":"\#(deviceID)","name":"Studio","revoked":\#(revoked)}],
         "workspaces":[{"id":"\#(folderID)","deviceId":"\#(deviceID)","name":"web","displayPath":"/home/me/web","gitRoot":"/home/me/web"}]}
        """#))
    }

    func testSessionDetailsUseWebWording() throws {
        let session = try chat(#"""
        "environment":{"kind":"linux","distro":"Ubuntu 24.04"},"online":true,"connection":"online","mode":"worktree",
        "lastConfirmedAt":"2026-12-14T10:00:00.000Z","controller":{"kind":"android","id":"pixel"},"controllerRevision":4,
        "worktree":{"path":"/home/me/.adastrion/wt/fix","branch":"fix-tests","baseCommit":"abc1234"},
        "queue":{"kind":"folder","ahead":1,"limit":1,"since":"2026-12-14T10:00:00Z"}
        """#)
        let details = CodeSessionDetails(chat: session, names: try names(), client: me)
        XCTAssertEqual(details.device, "Studio")
        XCTAssertEqual(details.connectionLabel.text, "Connected")
        XCTAssertEqual(details.environment, "Linux · Ubuntu 24.04")
        XCTAssertEqual([details.folder, details.path, details.branch, details.base], ["web", "/home/me/.adastrion/wt/fix", "fix-tests", "abc1234"])
        XCTAssertEqual(details.mode, "In its own worktree")
        XCTAssertEqual(details.controller, "The Android app has control")
        XCTAssertTrue(details.otherHolds)
        XCTAssertEqual(details.resume, "adastrion code --resume \(chatID)")
        XCTAssertEqual(details.queue?.chip, "Waiting · 1 ahead")
        XCTAssertEqual(details.queue?.detail, "Another session is working in web")
        let now = CodeSession.date("2026-12-14T10:07:30Z")!
        XCTAssertEqual(CodeSession.lastConfirmed("2026-12-14T10:00:00.000Z", now: now), "Last confirmed 7m ago")
        XCTAssertEqual(CodeSession.lastConfirmed("", now: now), "Never confirmed")

        // a direct session: the folder's path, a revoked device by name, nobody in control
        let direct = try chat(#""environment":{"kind":"windows","os":"Windows_NT 10.0.22631"},"online":false,"connection":"revoked","mode":"direct""#)
        let plain = CodeSessionDetails(chat: direct, names: try names(revoked: true), client: me)
        XCTAssertEqual([plain.device, plain.connectionLabel.text, plain.environment, plain.path, plain.mode, plain.controller],
                       ["Studio (signed out)", "Device signed out", "Windows 11", "/home/me/web", "Directly in the folder", "No one has control"])
        XCTAssertNil(plain.queue)
        XCTAssertEqual(CodeSessionDetails(chat: direct, names: CodeNames(named: false), client: me).device, "Signed-out device")
        XCTAssertEqual(CodeNames(named: false).folder(direct.execution).name, "Folder")
        XCTAssertEqual(CodeNames().folder(direct.execution).name, "Removed folder")
    }

    func testControllerEnvironmentAndQueueWords() throws {
        XCTAssertEqual(CodeSession.controller(Record(["kind": "ios", "id": "phone-1"]), client: me, device: nil), "You have control")
        XCTAssertEqual(CodeSession.controller(Record(["kind": "ios", "id": "phone-2"]), client: me, device: nil), "Another iPhone has control")
        XCTAssertEqual(CodeSession.controller(Record(["kind": "macos", "id": "mac"]), client: me, device: nil), "The Mac app has control")
        XCTAssertEqual(CodeSession.controller(Record(["kind": "tui", "id": "t"]), client: me, device: "Studio"), "Terminal on Studio has control")
        XCTAssertEqual(CodeSession.controller(Record(["kind": "cli", "id": "t"]), client: me, device: nil), "A terminal has control")
        XCTAssertEqual(CodeSession.controller(Record(["kind": "robot_arm", "id": "r"]), client: me, device: nil), "Robot arm has control")
        XCTAssertEqual(CodeSession.environment(Record(["kind": "wsl", "distro": "Ubuntu", "hostLabel": "DESK-PC"])), "WSL · Ubuntu on DESK-PC")
        XCTAssertEqual(CodeSession.environment(Record(["kind": "windows", "os": "Windows_NT 10.0.19045"])), "Windows 10")
        XCTAssertEqual(CodeSession.environment(Record(["kind": "macos", "os": "macOS 15.2"])), "macOS · macOS 15.2")
        XCTAssertEqual(CodeSession.environment(Record()), "Unknown")
        XCTAssertEqual(CodeSession.connection(Record(["online": true])), "online")
        XCTAssertEqual(CodeSession.connectionLabel("offline").text, "Device offline")
        XCTAssertEqual(CodeSession.queueChip(Record(["ahead": 0])), "Waiting · next")
        XCTAssertEqual(CodeSession.queueDetail(Record(["kind": "computer", "limit": 2]), computer: "Studio", folder: nil), "Studio runs 2 agents at once")
        XCTAssertEqual(CodeSession.queueDetail(Record(["kind": "folder", "limit": 3]), computer: nil, folder: nil), "All 3 agents sharing this folder are busy")
        XCTAssertEqual(CodeSession.queueDetail(Record(["kind": "replies", "limit": 4]), computer: nil, folder: nil),
                       "Waiting for an AI reply slot (4 at once for your account)")
        let now = CodeSession.date("2026-12-14T12:00:00Z")!
        XCTAssertEqual(CodeSession.reconnectBanner(connected: true, connection: "offline", lastConfirmedAt: "2026-12-14T09:00:00Z", device: "Studio", now: now)?.title,
                       "Studio is offline")
        XCTAssertEqual(CodeSession.reconnectBanner(connected: false, connection: "online", lastConfirmedAt: "2026-12-14T09:00:00Z", device: nil, now: now)?.detail,
                       "Last confirmed 3h ago")
        XCTAssertNil(CodeSession.reconnectBanner(connected: true, connection: "online", lastConfirmedAt: "", device: nil, now: now))
    }

    func testDeliveryRowsAndActions() throws {
        let ids = (0..<6).map { _ in UUID().uuidString }
        // Core lists commands newest first
        let commands = try record(#"""
        {"commands":[
          {"id":"\#(ids[0])","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"saved","note":"","createdAt":"2026-12-14T10:05:00Z","text":"Third",
           "queue":{"kind":"computer","ahead":2,"limit":1,"since":"2026-12-14T10:05:00Z"}},
          {"id":"\#(ids[1])","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"sent","note":"","createdAt":"2026-12-14T10:04:00Z","text":"Second",
           "deviceReceiptAt":"2026-12-14T10:04:01Z"},
          {"id":"\#(ids[2])","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"recovery","note":"Interrupted. Review activity before continuing.",
           "createdAt":"2026-12-14T10:03:00Z","text":"Reviewed"},
          {"id":"\#(ids[3])","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"preparing","note":"","createdAt":"2026-12-14T10:02:00Z","text":"In history"},
          {"id":"\#(ids[4])","chatId":"\#(chatID)","kind":"answer","source":"chat","state":"failed","note":"","createdAt":"2026-12-14T10:01:00Z","text":"Yes"},
          {"id":"\#(ids[5])","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"completed","note":"","createdAt":"2026-12-14T10:00:00Z","text":"Done"}]}
        """#).records("commands")
        let rows = CodeSession.delivery(commands, confirmed: [ids[3]], connection: "online", device: "Studio", folder: "web")
        XCTAssertEqual(rows.map(\.id), [ids[4], ids[2], ids[1], ids[0]])
        XCTAssertEqual(rows.map(\.label), ["Failed", "Needs review", "Received by Studio · Waiting for the agent", "Waiting · 2 ahead · Studio runs 1 agent at once"])
        XCTAssertEqual(rows.map(\.waiting), [false, false, true, true])
        XCTAssertEqual(rows[1].note, "Interrupted. Review activity before continuing.")
        XCTAssertEqual([rows[0].retry, rows[0].review, rows[1].retry], [false, true, true])
        XCTAssertEqual(rows[1].tone, .warn)

        let offline = CodeSession.delivery([commands[3]], confirmed: [], connection: "offline", device: nil, folder: nil)
        XCTAssertEqual(offline.first?.label, "Sending to the device")
        let saved = commands[0].merging(["queue": NSNull()])
        XCTAssertEqual(CodeSession.delivery([saved], confirmed: [], connection: "updating", device: "Studio", folder: nil).first?.label,
                       "Waiting for Studio to come online")
        XCTAssertEqual(CodeSession.delivery([saved], confirmed: [], connection: "revoked", device: "Studio", folder: nil).first?.label,
                       "The device was signed out: this message will not be sent")

        var timeline = Transcript()
        timeline.page(Record(["commands":commands.map(\.fields)]))
        let queue = try XCTUnwrap(HeldQueue(timeline.deliveries,chat:chatID))
        XCTAssertEqual(queue.saved,[ids[0]])
        XCTAssertEqual(queue.reviews,[ids[2]])
        XCTAssertEqual(queue.resolve(discard:false).path,"/api/chats/\(chatID)/queue-review")
        XCTAssertEqual(queue.resolve(discard:true).body?["action"] as? String,"discard")
        XCTAssertNotNil(try queue.retry(commands[2]).body?["queue"])
        XCTAssertThrowsError(try queue.retry(commands[4]))
        XCTAssertNil(HeldQueue(commands,chat:UUID().uuidString))
        timeline.frame(Record(["type":"command.updated","command":commands[0].merging(["state":"cancelled"]).fields]))
        XCTAssertNil(HeldQueue(timeline.deliveries,chat:chatID))
        let read = try DeliveryAction.read.change(for: commands[0], in: chatID)
        XCTAssertEqual([read.method, read.path], ["GET", "/api/chats/\(chatID)/commands/\(ids[0])"])
        let retry = try DeliveryAction.retry.change(for: commands[2], in: chatID)
        XCTAssertEqual([retry.method, retry.body?["action"] as? String], ["POST", "retry"])
        XCTAssertEqual(try DeliveryAction.dismiss.change(for: commands[4], in: chatID).body?["action"] as? String, "dismiss")
        XCTAssertThrowsError(try DeliveryAction.retry.change(for: commands[4], in: chatID), "an answer is not sent again")
        XCTAssertThrowsError(try DeliveryAction.dismiss.change(for: commands[0], in: chatID), "only a stopped message")
        XCTAssertThrowsError(try DeliveryAction.read.change(for: commands[0], in: UUID().uuidString), "another chat's command")
    }

    func testStopNeedsNoControl() throws {
        let session = try chat(#""connection":"offline","controller":{"kind":"web","id":"tab"}"#)
        let stop = try CodeSession.stop(session)
        XCTAssertEqual([stop.method, stop.path], ["POST", "/api/chats/\(chatID)/abort"])
        XCTAssertThrowsError(try CodeSession.stop(session.merging(["workItemId": UUID().uuidString])))
        XCTAssertThrowsError(try CodeSession.stop(Record(["id": chatID])), "not a Code session")
        XCTAssertEqual(CodeSession.stopOutcome("idle", device: "Studio")?.confirmed, true)
        XCTAssertEqual(CodeSession.stopOutcome("pending", device: nil)?.text, "Stop sent, waiting for the device to confirm")
        XCTAssertEqual(CodeSession.stopOutcome("offline", device: "Studio")?.text, "Studio is offline: it stops when it is back")
        XCTAssertEqual(CodeSession.stopOutcome("unconfirmed", device: "")?.text,
                       "Stop not confirmed: The device did not acknowledge it, so its processes may still run")
        XCTAssertEqual(CodeSession.stopOutcome("device_lost", device: nil)?.text, "Stop: device lost")
        XCTAssertNil(CodeSession.stopOutcome("", device: nil))
    }

    func testLiveBootResumeAndHistoryUnavailable() throws {
        let boot = UUID().uuidString
        let paused = try chat(#""connection":"online","liveBoot":{"resumeRequired":true,"currentBootId":"\#(boot)","generation":3,"revision":7}"#)
        let resume = try CodeSession.resumeBoot(paused)
        XCTAssertEqual(resume.path, "/api/code/live-boot/sessions/\(chatID)/resume")
        XCTAssertEqual(resume.body?["bootId"] as? String, boot)
        XCTAssertEqual([resume.body?["expectedGeneration"] as? Int, resume.body?["expectedRevision"] as? Int], [3, 7])
        let offline = try chat(#""connection":"offline","liveBoot":{"resumeRequired":true,"currentBootId":"\#(boot)","generation":3,"revision":7}"#)
        XCTAssertThrowsError(try CodeSession.resumeBoot(offline))
        XCTAssertThrowsError(try CodeSession.resumeBoot(try chat(#""connection":"online","liveBoot":{"resumeRequired":false}"#)))
        XCTAssertEqual(CodeSession.historyUnavailable(CoreError("Too large.", status: 413, code: "replica_too_large")), "Too large.")
        XCTAssertNil(CodeSession.historyUnavailable(CoreError("Gone.", status: 404, code: "not_found")))
    }

    func testChangesAndNumberedDiff() throws {
        let changes = try record(#"""
        {"changes":{"held":true,"startedAt":"2026-12-14T10:00:00Z","head":null,"complete":false,"more":2,"problems":[],
          "files":[{"path":"src/a.ts","change":"renamed","by":"agent","from":"src/old.ts"},{"path":"b.md","change":"modified","by":"mixed"}]}}
        """#).object("changes")
        XCTAssertEqual(CodeSession.changesHeader(changes), "Changes so far in this run · 4 files · the list may be incomplete")
        let file = changes.records("files")[0]
        XCTAssertEqual(CodeSession.changeLabel(file.text("change"), from: file.text("from")) + " · " + CodeSession.attribution(file.text("by")),
                       "Renamed from src/old.ts · By the agent")
        XCTAssertEqual(CodeSession.attribution("uncertain"), "Not certain who")
        XCTAssertEqual(CodeSession.changesHeader(Record(["complete": true, "files": [["path": "x"]]])), "Changes of the last run · 1 file")

        let page = try record(#"""
        {"path":"src/a.ts","page":0,"pages":1,"baseline":"index","change":"modified","by":"manual","binary":false,"tooLarge":false,"linked":false,"cut":0,
         "hunks":[{"oldStart":3,"oldLines":2,"newStart":3,"newLines":3,"lines":[" keep","-gone","+new","+more","\\ No newline at end of file"]}]}
        """#)
        let rows = CodeSession.diffRows(page.records("hunks"))
        XCTAssertEqual(rows.map(\.text), ["@@ -3,2 +3,3 @@", "keep", "gone", "new", "more", "\\ No newline at end of file"])
        XCTAssertEqual(rows.map(\.old), [nil, 3, 4, nil, nil, nil])
        XCTAssertEqual(rows.map(\.new), [nil, 3, nil, 4, 5, nil])
        XCTAssertEqual(rows[5].kind, .meta)
        XCTAssertEqual(CodeSession.diffSummary(page), "Modified · Not by the agent · compared with the index (its start was not kept)")
        XCTAssertNil(CodeSession.diffEmpty(page, rows: rows.count))
        XCTAssertEqual(CodeSession.diffEmpty(Record(["binary": true]), rows: 0), "A binary file: no diff to show.")
        XCTAssertEqual(CodeSession.diffEmpty(Record(["baseline": "none"]), rows: 0), "Its start is unknown, so there is nothing to compare with.")
        XCTAssertEqual(CodeSession.diffSummary(Record(["baseline": "start"])), "Not changed in this run")
    }

    /// Review 05 #6, #10: a matched prompt Core moved to review keeps its row; Retry only where Core would take it.
    func testReviewedPromptKeepsItsRowAndRetryFollowsDeviceAndBoot() throws {
        let id = UUID().uuidString
        let recovery = try record(#"{"id":"\#(id)","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"recovery","note":"","createdAt":"2026-12-14T10:03:00Z","text":"Fix"}"#)
        let rows = CodeSession.delivery([recovery], confirmed: [id], connection: "online", device: "Studio", folder: "web")
        let row = try XCTUnwrap(rows.first, "in the transcript, and blocking new messages until reviewed")
        XCTAssertEqual([row.id], [id])
        XCTAssertEqual([row.retry, row.review], [true, true])
        XCTAssertTrue(CodeSession.delivery([recovery.merging(["state": "sent"])], confirmed: [id], connection: "online", device: nil, folder: nil).isEmpty)
        let revoked = CodeSession.delivery([recovery], confirmed: [], connection: "revoked", device: nil, folder: nil)
        XCTAssertEqual([revoked[0].retry, revoked[0].review], [false, true], "Core refuses a signed-out device: Dismiss only")
        let boot = CodeSession.delivery([recovery], confirmed: [], connection: "online", device: nil, folder: nil, bootWaiting: true)
        XCTAssertEqual([boot[0].retry, boot[0].review], [false, true])
        XCTAssertTrue(CodeSession.delivery([recovery], confirmed: [], connection: "offline", device: nil, folder: nil)[0].retry, "offline, it queues")
    }

    /// Review 05 #9: Stop for a hidden queue or an unconfirmed stop; never for a signed-out device or a work item.
    func testStopEligibility() throws {
        let idle = try chat(#""connection":"online""#)
        func stop(_ chat: Record, running: Bool = false, unconfirmed: Bool = false, history: Bool = false) -> Bool {
            CodeSession.canStop(chat, running: running, stopUnconfirmed: unconfirmed, historyUnavailable: history, rows: [])
        }
        XCTAssertFalse(stop(idle))
        XCTAssertTrue(stop(idle, history: true), "Core sent no commands: a queued message may be hidden")
        XCTAssertTrue(stop(idle, unconfirmed: true))
        XCTAssertTrue(stop(try chat(#""connection":"online","stopUnconfirmed":true"#)))
        XCTAssertTrue(stop(idle, running: true))
        XCTAssertFalse(stop(try chat(#""connection":"revoked""#), running: true, unconfirmed: true, history: true))
        XCTAssertFalse(stop(idle.merging(["workItemId": UUID().uuidString]), running: true))
    }

    /// Verify 05 #7: a read begun before Retry or during its request never brings the row back; one begun after it does.
    func testReadsBegunBeforeAnActionAreDropped() {
        var reads = SessionReads()
        let before = reads.begin()
        reads.act(on: "c1")
        let during = reads.begin()
        XCTAssertTrue(reads.hides("c1"))
        XCTAssertFalse(reads.finish(during), "answered while the request is out")
        reads.acted()
        XCTAssertFalse(reads.finish(before), "began before Retry")
        XCTAssertFalse(reads.finish(during), "began during Retry's request")
        XCTAssertFalse(reads.fresh(during), "its error is old news too")
        let after = reads.begin()
        XCTAssertTrue(reads.fresh(after))
        XCTAssertTrue(reads.hides("c1"), "a failed later read leaves the row hidden")
        XCTAssertTrue(reads.finish(after))
        XCTAssertFalse(reads.hides("c1"))
    }

    /// Verify 05 #9 and #10: Stop and Retry follow the newer of the socket's copy and the session read.
    func testNewerCopyDecidesStopAndRetry() throws {
        let id = UUID().uuidString
        let recovery = try record(#"{"id":"\#(id)","chatId":"\#(chatID)","kind":"prompt","source":"chat","state":"recovery","note":"","createdAt":"2026-12-14T10:03:00Z","text":"Fix"}"#)
        func decide(_ live: Record) -> (retry: Bool, stop: Bool) {
            let ex = live.execution
            let rows = CodeSession.delivery([recovery], confirmed: [], connection: CodeSession.connection(ex), device: nil, folder: nil,
                                            bootWaiting: ex.object("liveBoot").flag("resumeRequired"))
            return (rows.first?.retry ?? false, CodeSession.canStop(live, running: false, stopUnconfirmed: false, historyUnavailable: false, rows: rows))
        }
        let socket = try chat(#""connection":"online","controllerRevision":2"#)
        XCTAssertEqual(decide(try XCTUnwrap(CodeSession.newer(socket, nil))).retry, true)
        let revoked = try chat(#""connection":"revoked","controllerRevision":3"#)
        XCTAssertEqual(decide(try XCTUnwrap(CodeSession.newer(socket, revoked))).retry, false)
        let boot = try chat(#""connection":"online","controllerRevision":3,"liveBoot":{"resumeRequired":true}"#)
        XCTAssertEqual(decide(try XCTUnwrap(CodeSession.newer(socket, boot))).retry, false)
        let stopping = try chat(#""connection":"online","controllerRevision":2,"stopUnconfirmed":true"#)
        XCTAssertEqual(decide(try XCTUnwrap(CodeSession.newer(socket, stopping))).stop, true, "same revision: the read is newer")
        let later = try chat(#""connection":"online","controllerRevision":4"#)
        XCTAssertEqual(decide(try XCTUnwrap(CodeSession.newer(later, revoked))).retry, true, "a later socket frame wins")
        XCTAssertNil(CodeSession.newer(nil, nil))
        XCTAssertEqual(CodeSession.newer(nil, revoked)?.execution.text("connection"), "revoked")
    }
}
