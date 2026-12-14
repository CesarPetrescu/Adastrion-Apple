// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let taskID = "11111111-1111-4111-8111-111111111111"
private let tapped = "22222222-2222-4222-8222-222222222222"
private let other = "33333333-3333-4333-8333-333333333333"
private let gone = "44444444-4444-4444-8444-444444444444"
private let elsewhere = "55555555-5555-4555-8555-555555555555"

/// Attention lists two posts of this task, one gone, and one of another task; each post answers with its own record.
private final class ReachFixture: URLProtocol {
    static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path
        Self.asked.append(path)
        var status = 200, body = #"{"error":"not_found","message":"Not found"}"#
        if path.hasPrefix("/api/chats/") {
            Self.asked.append(request.url!.query ?? "")
            body = #"{"older":true,"run":{"running":false},"messages":[{"entryId":"e1","message":{"id":"m1","role":"user","content":"Check it"}},"# +
                #"{"entryId":"e2","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"Done"}]}}]}"#
        } else if path == "/api/attention" {
            body = #"{"items":[{"kind":"consent","taskId":"\#(taskID)","postId":"\#(other)"},{"kind":"consent","taskId":"\#(taskID)","postId":"\#(gone)"},"# +
                #"{"kind":"consent","taskId":"\#(elsewhere)","postId":"\#(elsewhere)"},{"kind":"task","taskId":"\#(taskID)"}]}"#
        } else if path.hasSuffix(gone) { status = 404 }
        else { body = #"{"post":{"id":"\#(path.split(separator: "/").last!)","taskId":"\#(taskID)","state":"pending_approval"}}"# }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ReachTests: XCTestCase {
    private let digest = String(repeating: "d", count: 64)
    private func post(_ fields: [String: Any]) -> Record {
        Record(["id": tapped, "taskId": taskID, "digest": digest, "state": "pending_approval", "capability": "chat_post", "rememberRevision": 4].merging(fields) { $1 })
    }

    func testAnswersFollowThePostState() throws {
        XCTAssertEqual(ReachAnswer.offered(post([:])), [.allowOnce, .decline])
        let deny = post(["canRemember": [["policy": "allow", "level": "chat", "revision": 2], ["policy": "deny", "level": "chat", "revision": 9]]])
        XCTAssertEqual(ReachAnswer.offered(deny), [.allowOnce, .decline, .dontAllowHere])
        XCTAssertEqual(ReachAnswer.offered(post(["capability": "code_work", "code": ["personHasControl": true]])), [.giveControlAndRun, .runWhenDone, .decline])
        XCTAssertEqual(ReachAnswer.offered(post(["review": ["outcome": "unavailable"]])), [.approveMyself, .retryReview, .decline])
        XCTAssertEqual(ReachAnswer.offered(post(["state": "approved", "waitReason": "human_control"])), [.giveControl, .cancel])
        XCTAssertEqual(ReachAnswer.offered(post(["state": "sent"])), [])
        XCTAssertEqual(ReachAnswer.offered(post(["state": "expired", "waitReason": "human_control"])), [])

        // allow once: the post's id and digest go to its task's consent route
        let allow = try ReachAnswer.allowOnce.change(post([:]), key: "k1")
        XCTAssertEqual(allow.path, "/api/agent-tasks/\(taskID)/consent")
        XCTAssertEqual(allow.body?["decision"] as? String, "approve")
        XCTAssertEqual(allow.body?["postId"] as? String, tapped)
        XCTAssertEqual(allow.body?["digest"] as? String, digest)
        XCTAssertNil(allow.body?["remember"])
        // don't allow here: a decline that remembers a deny at the offer's revision
        let never = try ReachAnswer.dontAllowHere.change(deny, key: "k2")
        XCTAssertEqual(never.body?["decision"] as? String, "decline")
        let remember = never.body?["remember"] as? [String: Any]
        XCTAssertEqual(remember?["policy"] as? String, "deny")
        XCTAssertEqual(remember?["expectedRevision"] as? Int, 9)
        let held = try ReachAnswer.giveControlAndRun.change(post(["capability": "code_work", "code": ["personHasControl": true]]), key: "k3")
        XCTAssertEqual(held.body?["decision"] as? String, "give_control_and_approve")
        // the reviewer's card and the control wait use their post routes
        let mine = try ReachAnswer.approveMyself.change(post(["review": ["outcome": "unavailable"]]), key: "k4")
        XCTAssertEqual(mine.path, "/api/reach/posts/\(tapped)/review")
        XCTAssertEqual(mine.body?["action"] as? String, "approve_myself")
        XCTAssertEqual(mine.body?["digest"] as? String, digest)
        let give = try ReachAnswer.giveControl.change(post(["state": "approved", "waitReason": "human_control"]), key: "k5")
        XCTAssertEqual(give.path, "/api/reach/posts/\(tapped)/control")
        XCTAssertEqual(give.body?["action"] as? String, "give_control")

        // nothing that the post no longer offers, and nothing without its package
        XCTAssertThrowsError(try ReachAnswer.allowOnce.change(post(["state": "sent"]), key: "k"))
        XCTAssertThrowsError(try ReachAnswer.dontAllowHere.change(post([:]), key: "k"))
        XCTAssertThrowsError(try ReachAnswer.allowOnce.change(post(["digest": ""]), key: "k"))
        XCTAssertThrowsError(try ReachAnswer.allowOnce.change(post(["id": "../x"]), key: "k"))
    }

    func testTaskPostsKeepTheTappedOneFirst() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReachFixture.self]
        let api = CoreAPI(origin: try Origin("https://example.invalid"), configuration: configuration)
        ReachFixture.asked = []
        let posts = try await api.reachPosts(task: taskID, keep: [tapped, other, tapped])
        XCTAssertEqual(posts.map(\.id), [tapped, other])
        XCTAssertEqual(ReachFixture.asked, ["/api/attention", "/api/reach/posts/\(tapped)", "/api/reach/posts/\(other)", "/api/reach/posts/\(gone)"])
        do { _ = try await api.reachPosts(task: "nope", keep: []); XCTFail("not a task id") } catch {}
    }

    func testRunTranscriptPagesBack() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReachFixture.self]
        let api = CoreAPI(origin: try Origin("https://example.invalid"), configuration: configuration)
        ReachFixture.asked = []
        var transcript = Transcript()
        transcript.page(try await api.history(taskID))
        XCTAssertEqual(transcript.posts.map(\.role), ["user", "assistant"])
        XCTAssertEqual(transcript.before, "e1")
        _ = try await api.history(taskID, before: "e1")
        XCTAssertEqual(ReachFixture.asked, ["/api/chats/\(taskID)", "limit=80", "/api/chats/\(taskID)", "before=e1&limit=80"])
        do { _ = try await api.history("../x"); XCTFail("not a chat id") } catch {}
    }

    func testCardTextHidesNothing() {
        XCTAssertEqual(ReachText.shown("Hi\u{200B}there\u{7}"), "Hi\\u{200b}there\\u{7}")
        XCTAssertEqual(ReachText.shown("❤\u{FE0F} ok\u{FE0F}"), "❤\u{FE0F} ok\u{FE0F}")
        XCTAssertEqual(ReachText.shown("\u{FE0F}x"), "\\u{fe0f}x")
        XCTAssertEqual(ReachText.shown("a\n\n\nb"), "a\n\n\nb")
        XCTAssertEqual(ReachText.shown("a\n\n \n\t\n\nb"), "a\n⋯ 4 blank lines ⋯\nb")
        XCTAssertEqual(ReachText.shown("tab\there\nline"), "tab\there\nline")
    }

    // R1: a group chat's post, even one for a thread, is denied for the whole group chat (Core writes the post's own
    // level); the body is the web's, and the words say so
    func testDontAllowHereNamesTheWholeGroupChat() throws {
        let thread = post(["target": ["kind": "room", "title": "#general · launch", "parentRoomId": other],
                           "canRemember": [["policy": "deny", "level": "room", "revision": 3]]])
        let body = try ReachAnswer.dontAllowHere.change(thread, key: "k").body ?? [:]
        XCTAssertEqual(Set((body["remember"] as? [String: Any] ?? [:]).keys), ["policy", "expectedRevision"], "no level: as the web, Core picks the post's own")
        XCTAssertEqual(ReachAnswer.place(thread), "the whole group chat “#general” and all its threads")
        XCTAssertEqual(ReachAnswer.place(post(["target": ["kind": "chat", "title": "Q4 budget"]])), "Q4 budget")
    }

    // R3: an answered card offers nothing until a read that started after the answer comes back
    func testAnsweredCardWaitsForAFreshRead() {
        let card = post(["canRemember": [["policy": "deny", "level": "chat", "revision": 1]]])
        var cards = ReachCards()
        let first = cards.begin()
        XCTAssertTrue(cards.apply([card], read: first))
        XCTAssertEqual(cards.offered(card), [.allowOnce, .decline, .dontAllowHere])
        let inFlight = cards.begin()
        cards.sent(card.id)
        XCTAssertEqual(cards.offered(card), [], "answered: nothing to send again")
        XCTAssertFalse(cards.apply([card], read: inFlight), "a read from before the answer can't bring the old card back")
        _ = cards.begin()                      // a read that fails: nothing applied
        XCTAssertEqual(cards.offered(card), [], "a failed reload leaves it answered")
        let fresh = cards.begin()
        XCTAssertTrue(cards.apply([post(["state": "approved"])], read: fresh))
        XCTAssertEqual(cards.answered, [])
        XCTAssertEqual(cards.posts.map { $0.map(\.id) }, [tapped])
        XCTAssertEqual(cards.offered(cards.posts![0]), [])
    }

    /// Verify round: an answer Core refused (4xx) moved nothing, so the card offers its answers again even if the reload
    /// fails; only the newest read may report a failure over the list.
    func testARefusedAnswerOffersTheCardAgain() {
        let card = post(["canRemember": [["policy": "deny", "level": "chat", "revision": 1]]])
        var cards = ReachCards()
        XCTAssertTrue(cards.apply([card], read: cards.begin()))
        let older = cards.begin()
        cards.sent(card.id)
        cards.refused(card.id)
        XCTAssertEqual(cards.offered(card), [.allowOnce, .decline, .dontAllowHere])
        let newest = cards.begin()
        XCTAssertFalse(cards.current(older))
        XCTAssertTrue(cards.current(newest))
    }
}

// R2: two saved messages with one role and time both show, on one page and across pages; the same entry shows once;
// a live frame still stands in for its saved message
final class TranscriptTieTests: XCTestCase {
    private func entry(_ id: String, _ role: String, _ text: String, _ ms: Int) -> [String: Any] {
        ["entryId": id, "message": ["role": role, "content": text, "timestamp": ms]]
    }

    func testTiedTimesKeepEveryMessage() {
        var t = Transcript()
        t.page(Record(["older": true, "run": ["running": false], "messages": [entry("e3", "user", "c", 2000), entry("e4", "user", "d", 2000), entry("e5", "assistant", "e", 3000)]]))
        XCTAssertEqual(t.posts.map(\.text), ["c", "d", "e"])
        t.page(Record(["older": false, "messages": [entry("e1", "user", "a", 1000), entry("e2", "user", "b", 2000), entry("e3", "user", "c", 2000)]]), older: true)
        XCTAssertEqual(t.posts.map(\.text), ["a", "b", "c", "d", "e"], "the overlapping entry once, the tie across pages kept")
        XCTAssertEqual(Set(t.posts.map(\.id)).count, 5)
        XCTAssertEqual(t.posts.first { $0.text == "c" }?.id, "user:2000", "the newest page keeps the id live frames use")
        XCTAssertNil(t.before)
    }
}
