// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class TranscriptTests: XCTestCase {
    func testReadWhileStreaming() {
        func view(_ y: CGFloat, _ height: CGFloat = 1000) -> TranscriptViewport {
            TranscriptViewport(bounds: CGRect(x: 0, y: y, width: 390, height: 600), height: height)
        }
        let bottom = view(400)
        XCTAssertTrue(view(400, 1200).follows(after: bottom, following: true))
        let reading = view(399.5)
        XCTAssertFalse(reading.follows(after: bottom, following: true))
        let longer = view(399.5, 1200)
        XCTAssertFalse(longer.follows(after: reading, following: false))
        XCTAssertFalse(view(599, 1200).follows(after: longer, following: false))
        XCTAssertTrue(view(600, 1200).follows(after: longer, following: false))
        XCTAssertFalse(view(399.5, 999.5).follows(after: reading, following: false))
    }

    func testResizeKeepsFollowMode() {
        func view(_ y: CGFloat, _ width: CGFloat, _ height: CGFloat, content: CGFloat = 1000) -> TranscriptViewport {
            TranscriptViewport(bounds: CGRect(x: 0, y: y, width: width, height: height), height: content)
        }
        let bottom = view(400, 780, 600)
        let narrow = view(350, 520, 650, content: 1200)
        XCTAssertTrue(narrow.follows(after: bottom, following: true), "Reflow while resizing is not a scroll up")
        XCTAssertFalse(bottom.follows(after: narrow, following: false), "Resizing back keeps the reader detached")
        XCTAssertFalse(view(349.5, 520, 650, content: 1200).follows(after: narrow, following: true))

        let phone = view(400, 390, 600), keyboard = view(400, 390, 300), pinned = view(700, 390, 300)
        XCTAssertTrue(keyboard.follows(after: phone, following: true))
        XCTAssertTrue(pinned.follows(after: keyboard, following: true))
        XCTAssertTrue(phone.follows(after: pinned, following: true))
        let reading = view(200, 390, 600), typing = view(200, 390, 300)
        XCTAssertFalse(typing.follows(after: reading, following: false))
        XCTAssertFalse(reading.follows(after: typing, following: false))
    }

    func testStreamingHeightSurvivesReformatAndReleasesOnCompletion() {
        let bounds = CGRect(x: 0, y: 400, width: 390, height: 600)
        let first = TranscriptViewport(bounds: bounds, height: 1000)
        let shorter = TranscriptViewport(bounds: bounds, height: 895)
        XCTAssertEqual(shorter.minimumHeight(after: first, reserved: 1000, live: true, following: true), 1000)
        XCTAssertEqual(shorter.minimumHeight(after: first, reserved: 1000, live: false, following: true), 0)
        let paused = TranscriptViewport(bounds: CGRect(x: 0, y: 399, width: 390, height: 600), height: 1000)
        XCTAssertEqual(paused.minimumHeight(after: first, reserved: 1000, live: false, following: false), 1000)
        let drag = TranscriptViewport(bounds: bounds.offsetBy(dx: 0, dy: -1), height: 895, reserved: 1000)
        XCTAssertFalse(drag.follows(after: shorter, following: true))
        XCTAssertTrue(shorter.follows(after: drag, following: false))
        XCTAssertEqual(shorter.minimumHeight(after: first, reserved: 1000, live: true, following: false), 1000)
        let collapsed = TranscriptViewport(bounds: bounds, height: 300)
        XCTAssertEqual(collapsed.minimumHeight(after: first, reserved: 1000, live: true, following: true), 500, "The last line stays in view")
        XCTAssertEqual(collapsed.minimumHeight(after: first, reserved: 1000, live: false, following: false), 500)
        // Another height, such as a keyboard or a window drag, keeps the space within its own limit.
        let shorterPane = TranscriptViewport(bounds: CGRect(x: 0, y: 399, width: 390, height: 599), height: 895)
        XCTAssertEqual(shorterPane.minimumHeight(after: first, reserved: 1000, live: false, following: false), 999)
        XCTAssertEqual(shorterPane.minimumHeight(after: first, reserved: 1000, live: true, following: true), 1000)
        let keyboard = TranscriptViewport(bounds: CGRect(x: 0, y: 700, width: 390, height: 300), height: 895)
        XCTAssertEqual(keyboard.minimumHeight(after: first, reserved: 1000, live: true, following: true), 995)
        let wider = TranscriptViewport(bounds: CGRect(x: 0, y: 0, width: 820, height: 600), height: 640)
        XCTAssertEqual(wider.minimumHeight(after: first, reserved: 1000, live: true, following: true), 640)
    }

    func testCoreFileBlocksAndImageNotesLeaveUserText() {
        let agent = "Look\n\n<attachments>\n- /chat/uploads/0a1b2c3d-spec.pdf (1234 bytes, application/pdf)\n- /chat/uploads/0a1b2c3e-a b.txt (5 bytes, text/plain)\n</attachments>\n\n[Image: original 2048x1536, displayed at 2000x1500.]"
        XCTAssertEqual(Post.splitAttachments(agent).text, "Look")
        XCTAssertEqual(Post.splitAttachments(agent).files, ["spec.pdf", "a b.txt"])
        let chat = "Summarize\n\n<attachment name=\"notes.md\" mime=\"text/markdown\">\n# hi\n</attachment>"
        XCTAssertEqual(Post.splitAttachments(chat).text, "Summarize")
        XCTAssertEqual(Post.splitAttachments(chat).files, ["notes.md"])
        XCTAssertEqual(Post.splitAttachments("Share test\n\n[Image: original 946x2048, displayed at 924x2000.]").text, "Share test")
        XCTAssertEqual(Post.splitAttachments("[Image: original 946x2048, displayed at 924x2000.]").text, "")
        // Typed text that only looks similar stays, and assistant messages are never touched.
        XCTAssertEqual(Post.splitAttachments("See [Image: x] here").text, "See [Image: x] here")
        let reply = Post(Record(["role":"assistant","timestamp":1,"content":chat]))
        XCTAssertEqual(reply.text, chat)
        XCTAssertTrue(reply.files.isEmpty)
        XCTAssertEqual(Post(Record(["role":"user","timestamp":2,"content":chat])).files, ["notes.md"])
    }

    func testFindInConversationKeepsTheOriginalTimeline() {
        var t = Transcript()
        let rows: [[String:Any]] = [
            ["entryId":"a","message":["role":"user","timestamp":1,"content":"Notes for the café"]],
            ["entryId":"b","message":["role":"assistant","timestamp":2,"content":"Hello"]]
        ]
        t.page(Record(["messages":rows]))
        XCTAssertEqual(t.matches("  CAFÉ "),[t.posts[0].id])
        XCTAssertTrue(t.matches(" ").isEmpty)
        XCTAssertEqual(t.posts.count,2)
    }

    let assistant: [String: Any] = ["role": "assistant", "timestamp": 10, "content": [["type":"text", "text":"Hello"]]]
    func testReconnectionAndHistory() {
        var t = Transcript()
        let events: [[String:Any]] = [
            ["type":"message_start", "message":assistant],
            ["type":"message_update", "assistantMessageEvent":["type":"text_delta", "delta":"Hel", "contentIndex":0]],
            ["type":"message_update", "assistantMessageEvent":["type":"text_delta", "delta":"lo", "contentIndex":0]]
        ]
        let frame = Record(["type":"run.snapshot", "run":["running":true], "events":events])
        t.frame(frame)
        t.frame(frame)
        XCTAssertEqual(t.posts.map(\.text), ["Hello"])
        t.frame(Record(["type":"pi", "event":["type":"message_end", "message":assistant]]))
        t.page(Record(["messages":[["entryId":"e", "message":assistant]], "older":true, "run":["running":false]]))
        XCTAssertEqual(t.before, "e")
        XCTAssertTrue(t.live.isEmpty)
        XCTAssertEqual(t.posts.map(\.text), ["Hello"])
        t.page(Record(["messages":[["entryId":"a", "message":["role":"user","timestamp":1, "content":"Hi"]]]]), older:true)
        XCTAssertEqual(t.posts.map(\.text), ["Hi","Hello"])
    }

    func testReloadKeepsEarlierSearchResultsOnlyWithOverlappingHistory() {
        func entry(_ id: String, _ text: String, _ stamp: Int) -> [String:Any] {
            ["entryId":id, "message":["role":"user", "timestamp":stamp, "content":text]]
        }
        var t = Transcript()
        let first = entry("a", "Trail notes", 1), second = entry("b", "Old title", 1)
        let latest = entry("c", "Latest", 2)
        t.page(Record(["older":true, "messages":[second]]))
        t.page(Record(["older":true, "messages":[first]]), older:true)
        let match = t.matches("Trail")
        t.page(Record(["older":true, "messages":[entry("b", "Updated title", 1), latest]]))
        XCTAssertEqual(t.posts.map(\.text), ["Trail notes", "Updated title", "Latest"])
        XCTAssertEqual(t.matches("Trail"), match)
        XCTAssertEqual(Set(t.posts.map(\.id)).count, 3)
        XCTAssertEqual(t.before, "a")

        t.page(Record(["older":true, "messages":[entry("d", "Different history", 3)]]))
        XCTAssertEqual(t.posts.map(\.text), ["Different history"])
        XCTAssertEqual(t.before, "d")
        t.page(Record(["older":false, "messages":[latest]]))
        XCTAssertEqual(t.posts.map(\.text), ["Latest"])
        XCTAssertNil(t.before)
    }

    func testQuestionsAndTools() {
        var t = Transcript()
        t.frame(Record(["type":"ui.request","request":["method":"confirm","id":"a"]]))
        XCTAssertEqual(t.questions.first?.id, "a")
        t.frame(Record(["type":"ui.resolved","id":"a"]))
        XCTAssertTrue(t.questions.isEmpty)
        for event in ["tool_execution_start", "tool_execution_update", "tool_execution_end"] {
            t.frame(Record(["type":"pi","event":["type":event,"toolCallId":"a","toolName":"read",
                 "result":["content":[["type":"text","text":"done"]]]]]))
        }
        XCTAssertEqual(t.posts.map(\.text), ["done"])
    }

    func testDeviceAdmissionAndStableRetry() throws {
        var d = PromptDraft()
        let c = Controller(kind:"ios", id:"a")
        let device = Record(["id":"mac","online":true,"appleControl":true])
        let chat = Record(["execution":["kind":"device","deviceId":"mac","controllerRevision":4]])
        d.edit(revision: 3)
        d.text = "Hello"
        XCTAssertThrowsError(try d.body(for:chat,controller:c,device:device,running:false))
        d.review(revision:4)
        let key = d.key
        for _ in 0..<2 {
            let input = try d.body(for:chat,controller:c,device:device,running:false)
            XCTAssertEqual(input["clientId"] as? String, key)
            XCTAssertEqual(input["expectedControllerRevision"] as? Int, 4)
        }
        XCTAssertThrowsError(try d.body(for:chat,controller:c,device:device.merging(["appleControl":false]),running:false))
        XCTAssertThrowsError(try d.body(for:chat,controller:c,device:device.merging(["online":false]),running:false))
        let held = chat.merging(["execution":chat.execution.merging(["controller":["kind":"web","id":"a"]]).fields])
        XCTAssertThrowsError(try d.body(for:held,controller:c,device:device,running:false))
        d.files = [DraftFile(name:"notes.md",data:Data(),image:false)]
        XCTAssertThrowsError(try d.body(for:chat,controller:c,device:device,running:false))
    }

    func testCredentialsStayOnOrigin() throws {
        for s in ["http://example.org", "https://alice@example.org", "https://example.org/path", "https://example.org?q=x"] {
            XCTAssertThrowsError(try Origin(s))
        }
        let api = CoreAPI(origin: try Origin("https://example.org:8443/"), cookie:"fixture")
        XCTAssertThrowsError(try api.request("//other.org"))
        let req = try api.request("/api/ws",query:["path":"a+b"],socket:true)
        XCTAssertEqual(req.url?.absoluteString,"wss://example.org:8443/api/ws?path=a%2Bb")
        XCTAssertEqual(req.value(forHTTPHeaderField:"Cookie"),"ac_session=fixture")
    }
}
