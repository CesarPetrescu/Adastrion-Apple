// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class LiveVideoTests: XCTestCase {
    private let audio = ["m=audio 9 UDP/TLS/RTP/SAVPF 111", "a=mid:0", "a=sendrecv", "a=rtpmap:111 opus/48000/2"]
    private let data = ["m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "a=mid:2"]
    private func video(_ direction: String, port: Int = 9, mid: String = "1", codec: String = "H264/90000", payload: String = "96") -> [String] {
        ["m=video \(port) UDP/TLS/RTP/SAVPF \(payload) 97", "a=mid:\(mid)", "a=\(direction)",
         "a=rtpmap:\(payload) \(codec)", "a=rtpmap:97 rtx/90000"]
    }
    private func sdp(_ sections: [String]..., newline: String = "\r\n") -> String {
        (["v=0", "o=- 1 2 IN IP4 127.0.0.1", "a=group:BUNDLE 0 1 2"] + sections.flatMap { $0 }).joined(separator: newline) + newline
    }
    private func answered(_ answer: String, ready: [String: Any] = ["type": "ready", "video": true]) throws -> LiveVoice {
        var call = try LiveVoice(offer: sdp(audio, video("sendonly"), data), video: true)
        try call.receive(Record(["type": "answer", "sdp": answer]))
        XCTAssertFalse(call.video)
        try call.receive(Record(ready))
        return call
    }

    func testModesKeepTheOldCallFirst() {
        func modes(_ conversation: [String: Any]) -> [LiveMode] { LiveMode.offered(Record(["conversation": conversation])) }
        let voice = LiveMode(live12: false, video: false)
        XCTAssertEqual(modes(["enabled": true, "protocol": "live-1.1"]), [voice])
        // Video without 1.2 is not a call this app can make.
        XCTAssertEqual(modes(["enabled": true, "video": true]), [voice])
        XCTAssertEqual(modes(["enabled": true, "live12": true]), [voice, LiveMode(live12: true, video: false)])
        XCTAssertEqual(modes(["enabled": true, "live12": true, "video": true]), [voice, LiveMode(live12: true, video: true)])
        XCTAssertEqual(modes(["enabled": false, "live12": true, "video": true]), [])
        XCTAssertEqual(LiveMode.offered(Record()), [])
        XCTAssertEqual(voice.title, "Live voice")
    }

    func testStartFrames() {
        let old = LiveVoice.start(chat: "c", offer: "o")
        XCTAssertEqual(old["protocol"] as? String, "live-1.1")
        XCTAssertEqual(Set(old.keys), ["type", "protocol", "chatId", "sdp"])
        XCTAssertNil(LiveVoice.start(chat: "c", offer: "o", video: true)["video"])
        let voice = LiveVoice.start(chat: "c", offer: "o", live12: true)
        XCTAssertEqual(voice["protocol"] as? String, "live-1.2")
        XCTAssertNil(voice["video"])
        XCTAssertEqual(LiveVoice.start(chat: "c", offer: "o", live12: true, video: true)["video"] as? Bool, true)
    }

    func testOfferIsCheckedBeforeItLeaves() {
        XCTAssertNoThrow(try LiveVoice(offer: sdp(audio, video("sendonly"), data), video: true))
        XCTAssertNoThrow(try LiveVoice(offer: sdp(audio, data), video: false))
        for bad in [sdp(audio, data), sdp(video("sendonly"), data), sdp(audio, video("sendrecv")), sdp(audio, video("sendonly", port: 0)),
                    sdp(audio, video("sendonly", codec: "VP8/90000")), sdp(audio, video("sendonly"), video("sendonly", mid: "3")), "nonsense"] {
            XCTAssertThrowsError(try LiveVoice(offer: bad, video: true))
        }
        XCTAssertThrowsError(try LiveVoice(offer: sdp(audio, video("sendonly")), video: false))
    }

    func testAnswerTakesVideo() throws {
        XCTAssertTrue(try answered(sdp(audio, video("recvonly"), data)).video)
        XCTAssertTrue(try answered(sdp(audio, video("recvonly"), data, newline: "\n")).video)
        // A session-level direction applies to sections that name none.
        let inherited = "v=0\r\na=recvonly\r\n" + (audio + video("recvonly").filter { $0 != "a=recvonly" } + data).joined(separator: "\r\n")
        XCTAssertTrue(try answered(inherited).video)
        // Core has the last word.
        XCTAssertFalse(try answered(sdp(audio, video("recvonly"), data), ready: ["type": "ready"]).video)
        XCTAssertFalse(try answered(sdp(audio, video("recvonly"), data), ready: ["type": "ready", "video": false]).video)
    }

    func testDeclinedVideoKeepsVoice() throws {
        for answer in [sdp(audio, video("inactive", port: 0), data), sdp(audio, video("recvonly", port: 0), data), sdp(audio, video("inactive"), data)] {
            let call = try answered(answer)
            XCTAssertTrue(call.ready)
            XCTAssertFalse(call.video)
        }
    }

    func testUnexpectedAnswersEndTheCall() throws {
        let offers = sdp(audio, video("sendonly"), data)
        for bad in [sdp(audio, video("sendrecv"), data), sdp(audio, video("sendonly"), data), sdp(audio, video("recvonly", mid: "9"), data),
                    sdp(audio, video("recvonly", payload: "102"), data), sdp(audio, video("recvonly", codec: "VP8/90000"), data),
                    sdp(video("recvonly"), audio, data), sdp(audio, data), sdp(audio, video("recvonly"), video("recvonly"), data),
                    sdp(audio, video("recvonly").filter { $0 != "a=recvonly" }, data), sdp(["m=audio 0 UDP/TLS/RTP/SAVPF 111", "a=mid:0"], video("recvonly"), data), ""] {
            var call = try LiveVoice(offer: offers, video: true)
            XCTAssertThrowsError(try call.receive(Record(["type": "answer", "sdp": bad])), bad)
            XCTAssertThrowsError(try call.receive(Record(["type": "ready", "video": true])))
        }
        // A voice-only 1.2 call never accepts video, nor does a second answer replace the first.
        var voice = try LiveVoice(offer: sdp(audio, data), video: false)
        XCTAssertThrowsError(try voice.receive(Record(["type": "answer", "sdp": sdp(audio, video("recvonly"), data)])))
        try voice.receive(Record(["type": "answer", "sdp": sdp(audio, data)]))
        XCTAssertThrowsError(try voice.receive(Record(["type": "answer", "sdp": sdp(audio, data)])))
        try voice.receive(Record(["type": "ready", "video": true]))
        XCTAssertFalse(voice.video)
    }

    func testLateCallbacksAreOvertaken() {
        var share = LiveShare()
        let first = share.begin(.camera)!
        XCTAssertNil(share.begin(.screen), "one view at a time")
        XCTAssertFalse(share.stop(), "nothing had been shared yet")
        XCTAssertFalse(share.holds(first))
        XCTAssertFalse(share.goLive(first), "a permission granted after Stop starts nothing")
        let second = share.begin(.screen)!
        XCTAssertFalse(share.goLive(first))
        XCTAssertTrue(share.goLive(second))
        XCTAssertTrue(share.live)
        XCTAssertTrue(share.stop())
        XCTAssertFalse(share.stop())
        XCTAssertNil(share.source)
    }

    func testStateIsSaidPlainly() throws {
        var share = LiveShare()
        XCTAssertEqual(share.label(muted: true), "")
        let attempt = share.begin(.camera)!
        XCTAssertEqual(share.label(muted: false), "Starting camera…")
        _ = share.goLive(attempt)
        _ = share.notice(id: "a")
        XCTAssertTrue(share.measured(500, attempt), "the first reading is only a baseline")
        XCTAssertEqual(share.label(muted: false), "Camera on · Connecting video…")
        XCTAssertTrue(share.measured(900, attempt))
        XCTAssertEqual(share.label(muted: false), "Camera on · Sending video")
        share.confirm("other")
        XCTAssertEqual(share.label(muted: false), "Camera on · Sending video")
        share.confirm("a")
        XCTAssertEqual(share.label(muted: true), "Mic muted · Camera on · Live is receiving video")
        for _ in 0..<8 { XCTAssertTrue(share.measured(900, attempt)) }
        XCTAssertEqual(share.label(muted: false), "Camera on · Video interrupted")
        for _ in 0..<15 { XCTAssertTrue(share.measured(900, attempt)) }
        XCTAssertTrue(share.measured(900, attempt - 1), "an old reading decides nothing")
        XCTAssertFalse(share.measured(900, attempt))
    }

    func testNoticesAndEvents() throws {
        var share = LiveShare()
        _ = share.goLive(share.begin(.camera)!)
        let on = try Record(data: XCTUnwrap(share.notice(id: "one")))
        XCTAssertEqual(Set(on.fields.keys), ["type", "event_id", "delegation_id", "content"])
        XCTAssertEqual(on.text("type"), "session.thinking.append")
        XCTAssertEqual(on.text("event_id"), "one")
        XCTAssertTrue(on.fields["delegation_id"] is NSNull)
        XCTAssertEqual(on.text("content"), "Sharing is active. Refer to the latest frames.")
        _ = share.stop()
        let off = try Record(data: XCTUnwrap(share.notice()))
        XCTAssertEqual(off.text("content"), "Sharing stopped. There is no live view now.")
        XCTAssertNotNil(UUID(uuidString: off.text("event_id")))

        XCTAssertEqual(LiveEvent(Data(#"{"type":"session.started","session":{"id":"s"}}"#.utf8)), .started)
        XCTAssertEqual(LiveEvent(Data(#"{"type":"session.thinking.appended","client_event_id":"one"}"#.utf8)), .appended("one"))
        for other in [#"{"type":"session.output_transcript.delta","delta":"private"}"#, "[]", "nope"] { XCTAssertNil(LiveEvent(Data(other.utf8))) }
    }

    func testScreenFrameSizes() {
        for (width, height) in [(1290, 2796), (2796, 1290), (1320, 2868), (750, 1334), (4000, 3000)] {
            let size = LiveShare.fit(width: width, height: height)
            XCTAssertLessThanOrEqual(((size.width + 15) / 16) * ((size.height + 15) / 16), 3600, "H.264 level 3.1")
            XCTAssertEqual(Double(size.width) / Double(size.height), Double(width) / Double(height), accuracy: 0.01)
            XCTAssertEqual(size.width % 2 + size.height % 2, 0)
        }
        XCTAssertEqual(LiveShare.fit(width: 640, height: 480).width, 640)
        XCTAssertEqual(LiveShare.fit(width: 0, height: 0).width, 2)
    }
}
