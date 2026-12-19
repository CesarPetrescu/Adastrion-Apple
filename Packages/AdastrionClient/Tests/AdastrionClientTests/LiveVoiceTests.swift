// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class LiveVoiceTests: XCTestCase {
    func testAudioAnswerLineEndings() throws {
        for newline in ["\r\n", "\n"] {
            var call = LiveVoice()
            let audio = "v=0" + newline + "m=audio 9 UDP/TLS/RTP/SAVPF 111" + newline
            XCTAssertThrowsError(try call.receive(Record(["type":"answer", "sdp":audio + "m=video 9"])))
            try call.receive(Record(["type":"answer", "sdp":audio]))
            XCTAssertThrowsError(try call.receive(Record(["type":"answer", "sdp":audio])))
            try call.receive(Record(["type":"ready"]))
            XCTAssertTrue(call.ready)
        }
    }

    func testHandshakeAndReview() throws {
        let api = CoreAPI(origin: try Origin("https://example.invalid"), cookie: "fixture")
        let socket = try api.liveVoiceSocket()
        XCTAssertEqual(socket.originalRequest?.url?.absoluteString, "wss://example.invalid/api/voice/conversation")
        XCTAssertEqual(socket.originalRequest?.value(forHTTPHeaderField: "Cookie"), "ac_session=fixture")
        XCTAssertEqual(LiveVoice.start(chat: "a", offer: "b")["protocol"] as? String, "live-1.1")
        var call = LiveVoice()
        let proposal = Record(["type":"proposal", "id":"a", "label":"Send"])
        try call.receive(proposal)
        XCTAssertNil(call.proposal)
        XCTAssertNil(call.toggleMute())
        XCTAssertThrowsError(try call.receive(Record(["type":"ready"])))
        XCTAssertThrowsError(try call.receive(Record(["type":"answer", "sdp":"v=0\nm=video 9"])))
        try call.receive(Record(["type":"answer", "sdp":"v=0\r\nm=audio 9"]))
        try call.receive(Record(["type":"ready"]))
        try call.receive(proposal)
        XCTAssertNil(call.decide("old", accept:true))
        XCTAssertEqual(call.toggleMute()?["muted"] as? Bool, true)
        XCTAssertNil(call.decide("a", accept:true))
        XCTAssertNil(call.proposal)
        XCTAssertEqual(call.toggleMute()?["muted"] as? Bool, false)
        try call.receive(proposal)
        XCTAssertEqual(call.decide("a", accept:false)?["accept"] as? Bool, false)
        XCTAssertNil(call.decide("a", accept:false))
        try call.receive(Record(["type":"caption","role":"assistant","text":"Hello"]))
        XCTAssertEqual(call.caption, "Hello")
        try call.receive(proposal)
        XCTAssertEqual(call.interrupt()?["type"] as? String, "interrupt")
        try call.receive(Record(["type":"caption","role":"assistant","text":"late"]))
        XCTAssertEqual(call.caption, "")
        XCTAssertNil(call.decide("a", accept:true))
        try call.receive(Record(["type":"caption","role":"user","text":"Again"]))
        XCTAssertFalse(call.interrupted)
        try call.receive(Record(["type":"result","text":"Finished","receipt":"r"]))
        try call.receive(Record(["type":"work","state":"running"]))
        XCTAssertEqual(call.result, "Finished")
        XCTAssertEqual(call.acknowledge()?["receipt"] as? String, "r")
        XCTAssertNil(call.acknowledge())
        XCTAssertThrowsError(try call.receive(Record(["type":"error","message":"Offline"])))
    }
}
