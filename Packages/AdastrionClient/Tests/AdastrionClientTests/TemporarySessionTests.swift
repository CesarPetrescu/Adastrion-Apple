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
        s.mode = "agent"
        XCTAssertTrue(s.start())
        let start = s.receive(frame(["type": "hello", "models": []]))
        XCTAssertEqual(start.first?["type"] as? String, "start")
        XCTAssertEqual([start.first?["mode"], start.first?["model"], start.first?["thinking"]] as? [String], ["agent", "SmartModel", "low"])
        XCTAssertNil(s.prompt("too early"))
        _ = s.receive(frame(["type": "ready"]))
        XCTAssertEqual(s.prompt("Hello")?["text"] as? String, "Hello")
        XCTAssertNil(s.prompt("again while running"))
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
        s.again()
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

    /// The socket goes to Core's private session route with this session's cookie.
    func testSocketRequest() throws {
        let task = try CoreAPI(origin: try Origin("https://core.invalid"), cookie: "abc").temporarySocket()
        XCTAssertEqual(task.originalRequest?.url?.absoluteString, "wss://core.invalid/api/private/connect")
        XCTAssertEqual(task.originalRequest?.value(forHTTPHeaderField: "Cookie"), "ac_session=abc")
        task.cancel()
    }
}
