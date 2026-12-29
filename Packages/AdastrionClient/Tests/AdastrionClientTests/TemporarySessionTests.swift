// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

final class TemporarySessionTests: XCTestCase {
    private func frame(_ fields: [String: Any]) -> Record { Record(fields) }

    /// Start, a prompt, the worker's answer and the deletion countdown, then the end: nothing of it is left.
    func testSessionRunsAndEndsWithNothingLeft() {
        var s = TemporarySession()
        XCTAssertFalse(s.start())
        s.status(frame(["enabled": true, "models": [["id": "SmartModel", "label": "Smart · local", "thinkingLevels": ["low", "high"], "piOnly": true]]]))
        XCTAssertEqual([s.model, s.thinking, s.harness], ["SmartModel", "low", "pi"])
        XCTAssertEqual(s.mode, "agent")
        XCTAssertTrue(s.start())
        let start = s.receive(frame(["type": "hello", "models": []]))
        XCTAssertEqual(start.first?["type"] as? String, "start")
        XCTAssertEqual([start.first?["mode"], start.first?["model"], start.first?["thinking"]] as? [String], ["agent", "SmartModel", "low"])
        s.draft = "too early"
        XCTAssertNil(s.prompt())
        _ = s.receive(frame(["type": "ready"]))
        s.draft = "Hello"
        XCTAssertEqual(s.prompt()?["text"] as? String, "Hello")
        XCTAssertEqual(s.draft, "")
        s.draft = "again while running"
        XCTAssertNil(s.prompt())
        // the worker echoes the person's message: it isn't shown twice
        _ = s.receive(frame(["type": "event", "event": ["type": "message_end", "message": ["role": "user", "content": "Hello", "timestamp": 1]]]))
        _ = s.receive(frame(["type": "event", "event": ["type": "message_end", "message": ["role": "assistant", "content": [["type": "text", "text": "Hi there"]], "timestamp": 2]]]))
        XCTAssertEqual(s.transcript.posts.map(\.text), ["Hello", "Hi there"])
        let now = Date()
        _ = s.receive(frame(["type": "state", "running": false, "deadline": (now.timeIntervalSince1970 + 9 * 60 + 5) * 1000 + 0.25]))
        XCTAssertEqual(s.line(now: now), "Deletes in 10 min")
        XCTAssertFalse(s.running)
        _ = s.receive(frame(["type": "failure", "message": "Private request refused."]))
        _ = s.receive(frame(["type": "ended"]))
        XCTAssertEqual(s.phase, .ended)
        XCTAssertTrue(s.transcript.posts.isEmpty)
        XCTAssertEqual(s.notice, "Private request refused.")
        s.mode = "chat"
        s.again()
        XCTAssertEqual(s.mode, "agent")
        XCTAssertEqual(s.phase, .new)
        XCTAssertNil(s.enabled)
    }

    func testLostConnectionAndUnavailable() {
        var s = TemporarySession()
        s.status(frame(["enabled": false, "unavailable": "worker image missing", "models": []]))
        XCTAssertFalse(s.start())
        XCTAssertEqual(s.notice, "Temporary sessions are unavailable: worker image missing")
        s.status(frame(["enabled": true, "models": [["id": "m", "thinkingLevels": ["off"]]]]))
        XCTAssertTrue(s.start())
        s.closed()
        XCTAssertEqual(s.phase, .ended)
        XCTAssertEqual(s.notice, "The connection closed. Start a new temporary session to continue.")
        XCTAssertEqual(TemporarySession.clamp("off", ["medium", "max"]), "medium")
        XCTAssertEqual(TemporarySession.clamp("max", ["low", "high"]), "high")
    }

    private func ready(_ s: inout TemporarySession, models: [[String: Any]] = [["id": "m", "thinkingLevels": ["off"]]]) {
        s.status(frame(["enabled": true, "models": models]))
        XCTAssertTrue(s.start())
        _ = s.receive(frame(["type": "hello"]))
        _ = s.receive(frame(["type": "ready"]))
    }

    /// Whatever was typed goes with the session, however it ends: End, Core's `ended` (expiry), or a lost socket.
    func testEveryEndClearsTheDraft() {
        for finish in [{ (s: inout TemporarySession) in s.end() },
                       { (s: inout TemporarySession) in _ = s.receive(Record(["type": "ended"])) },
                       { (s: inout TemporarySession) in s.closed() }] {
            var s = TemporarySession()
            ready(&s)
            s.draft = "private follow-up"
            finish(&s)
            XCTAssertEqual(s.phase, .ended)
            XCTAssertEqual(s.draft, "")
        }
    }

    /// Premium and verified models run with Pi only, like `piOnly`: chosen after DSH, the start frame still asks for Pi.
    func testPremiumAndVerifiedModelsUsePi() {
        for flag in ["piOnly", "premium", "verified"] {
            var s = TemporarySession()
            s.status(frame(["enabled": true, "models": [["id": "open", "thinkingLevels": ["off"]], ["id": "paid", "thinkingLevels": ["off"], flag: true]]]))
            XCTAssertFalse(s.piOnly)
            s.harness = "dsh"
            s.choose("paid")
            XCTAssertTrue(s.piOnly)
            XCTAssertEqual(s.harness, "pi")
            s.harness = "dsh"
            XCTAssertTrue(s.start())
            XCTAssertEqual(s.receive(frame(["type": "hello"])).first?["harness"] as? String, "pi", flag)
        }
    }

    /// Core counts 100,000 UTF-16 units: 50,001 emoji are over it. The draft stays whole and isn't sent.
    func testTheLimitCountsUTF16AndKeepsTheDraft() {
        var s = TemporarySession()
        ready(&s)
        s.draft = String(repeating: "😀", count: 50_001)
        XCTAssertEqual(s.overLimit, 100_002)
        XCTAssertNil(s.prompt())
        XCTAssertEqual(s.draft.count, 50_001)
        s.draft = String(repeating: "a", count: 100_000)
        XCTAssertNil(s.overLimit)
        XCTAssertEqual((s.prompt()?["text"] as? String)?.count, 100_000)
    }

    /// A refusal belongs to its turn: after a prompt that worked, a normal end doesn't show it again.
    func testANewPromptForgetsTheLastFailure() {
        var s = TemporarySession()
        ready(&s)
        s.draft = "first"
        _ = s.prompt()
        _ = s.receive(frame(["type": "failure", "message": "Private request refused."]))
        _ = s.receive(frame(["type": "state", "running": false]))
        s.draft = "second"
        XCTAssertNotNil(s.prompt())
        _ = s.receive(frame(["type": "state", "running": false]))
        _ = s.receive(frame(["type": "ended"]))
        XCTAssertEqual(s.notice, "")
        s.again()
        ready(&s)
        s.draft = "third"
        _ = s.prompt()
        _ = s.receive(frame(["type": "failure", "message": "Refused again."]))
        s.closed()
        XCTAssertEqual(s.notice, "Refused again.", "a failure of the current turn still explains the end")
    }

    /// The socket goes to Core's private session route with this session's cookie.
    func testSocketRequest() throws {
        let task = try CoreAPI(origin: try Origin("https://core.invalid"), cookie: "abc").temporarySocket()
        XCTAssertEqual(task.originalRequest?.url?.absoluteString, "wss://core.invalid/api/private/connect")
        XCTAssertEqual(task.originalRequest?.value(forHTTPHeaderField: "Cookie"), "ac_session=abc")
        task.cancel()
    }
}
