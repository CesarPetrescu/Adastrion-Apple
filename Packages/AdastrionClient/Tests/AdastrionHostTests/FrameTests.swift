// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionHost

/// Fixtures come from Core's own encoder (encodeFrame, commandFrames) and Node's Ed25519; the outgoing frames below
/// were checked with Core's decodeFrame as companion frames.
final class FrameTests: XCTestCase {
    func testSplitFileFrame() throws {
        var reader = FrameReader()
        let content = Data(repeating:123,count:131072).base64EncodedString()
        let frame:Frame = ["type":"rpc.req","method":"files/import-write","params":["data":content]]
        let raw = Data(try Wire.encode(frame,negotiated:Wire.protocolVersion).utf8)
        var found:Frame?
        for start in stride(from:0,to:raw.count,by:16374) {
            found = try reader.accept(raw[start..<min(start+16374,raw.count)],negotiated:1,partial:true)
        }
        XCTAssertEqual((found?["params"] as? Frame)?["data"] as? String,content)
        XCTAssertEqual(reader.pieces,0)
        XCTAssertThrowsError(try reader.accept(raw.prefix(100),negotiated:1,partial:false))
        reader = FrameReader()
        XCTAssertNil(try reader.accept(raw.prefix(100),negotiated:1,partial:true))
        XCTAssertThrowsError(try reader.accept(Data(repeating:1,count:Wire.maxFrameBytes),negotiated:1,partial:true))
    }

    let chat = "0f4b6a6e-0000-4000-8000-000000000002"

    /// Node signs deterministically; CryptoKit on Apple platforms randomizes Ed25519 signatures, so the check is that
    /// Node's signature verifies for the message this host builds, and that this host's own signature verifies.
    func testSignatureMatchesCore() throws {
        let key = try InstallationKey(raw: Data(repeating: 7, count: 32))
        XCTAssertEqual(key.publicKey, "6kpsY-KcUgq-9VB7Ey7F-ZVHdq6-vnuSQh7qaRRG0iw")
        let h = try key.headers(method: "get", path: "/api/code/connect", bind: "adc_at_test",
                                now: Date(timeIntervalSince1970: 1765600000), nonce: "AAAAAAAAAAAAAAAAAAAAAA")
        XCTAssertEqual(h["x-adastrion-timestamp"], "1765600000")
        let message = Data("adastrion-code-sig-v1\nGET\n/api/code/connect\n1765600000\nAAAAAAAAAAAAAAAAAAAAAA\n\(sha256Hex(Data("adc_at_test".utf8)))".utf8)
        let unURL = { (s: String) in Data(base64Encoded: s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "==")! }
        XCTAssertTrue(key.verify(unURL("kmApzh36LoJ_XOCXGv5amTCCokbCp8grszNvPpSBBnyEvLrwHypT84dNr9Yozb3Y1oNXRDATQY0UKw1ikbD5Cg"), message: message), "Node's signature")
        let mine = try XCTUnwrap(h["x-adastrion-signature"])
        XCTAssertEqual(mine.count, 86)
        XCTAssertTrue(key.verify(unURL(mine), message: message), "this host's signature")
        XCTAssertEqual(InstallationKey().publicKey.count, 43)
    }

    func testDecodesCoreFrames() throws {
        let ack = try Wire.decode(#"{"v":1,"type":"hello.ack","protocol":1,"capabilities":["files","replication"],"connectionGeneration":3,"updateHold":false}"#)
        XCTAssertEqual(ack["capabilities"] as? [String], ["files", "replication"])
        let start = try Wire.decode(#"{"v":1,"type":"rpc.req","id":"start:0f4b6a6e-0000-4000-8000-000000000001","method":"session/start","chatId":"0f4b6a6e-0000-4000-8000-000000000002","params":{"workspaceId":"0f4b6a6e-0000-4000-8000-000000000003","mode":"direct","config":{"model":"SmartModel","thinking":"off","models":[],"appendSystem":""}}}"#)
        XCTAssertEqual((start["params"] as? Frame)?["mode"] as? String, "direct")
        let command = try Wire.decode(#"{"v":1,"chatId":"0f4b6a6e-0000-4000-8000-000000000002","generation":0,"commandId":"0f4b6a6e-0000-4000-8000-000000000004","kind":"prompt","type":"command","payload":{"message":"[Core command 0f4b6a6e-0000-4000-8000-000000000004 0f4b6a6e-0000-4000-8000-000000000005]\nHello","streamingBehavior":"steer"}}"#)
        XCTAssertTrue(((command["payload"] as? Frame)?["message"] as? String)?.hasSuffix("]\nHello") == true)
        let answer = try Wire.decode(#"{"v":1,"type":"answer","chatId":"0f4b6a6e-0000-4000-8000-000000000002","generation":1,"questionId":"q1","requestKey":"answer:q1","response":{"value":"b"}}"#)
        XCTAssertEqual((answer["response"] as? Frame)?["value"] as? String, "b")
        let resume = try Wire.decode(#"{"v":1,"type":"session.resume","chatId":"0f4b6a6e-0000-4000-8000-000000000002","cursor":{"generation":0,"seq":0},"replica":{"generation":0,"offset":0,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}}"#)
        XCTAssertEqual((resume["replica"] as? Frame)?["sha256"] as? String, sha256Hex(Data()))
    }

    func testRefusesWhatCoreNeverSends() {
        func refused(_ text: String) -> String? { do { _ = try Wire.decode(text); return nil } catch let e as Wire.Refused { return e.reason } catch { return "other" } }
        XCTAssertEqual(refused(#"{"v":1,"type":"hello","protocol":1}"#), "unknown_type") // a companion frame
        XCTAssertEqual(refused(#"{"v":2,"type":"stop","chatId":"a","generation":1,"requestKey":"k"}"#), "unsupported_protocol")
        XCTAssertNil(refused(#"{"v":2,"type":"error","code":"x","message":"y"}"#)) // readable at any version
        XCTAssertEqual(refused(#"{"v":1,"type":"stop","chatId":"../x","generation":1,"requestKey":"k"}"#), "bad_frame")
        XCTAssertEqual(refused("[1]"), "bad_json")
        XCTAssertEqual(refused(String(repeating: " ", count: Wire.maxFrameBytes + 1)), "frame_too_large")
    }

    /// Each line is what Core's decodeFrame accepts from a companion (checked once with Core's protocol.ts).
    func testEncodesCompanionFrames() throws {
        let replicate = Wire.chunks(Data("{}\n".utf8), head: ["type": "replicate", "chatId": chat, "generation": 1, "mode": "append", "offset": 0, "prefixSha256": sha256Hex(Data())])
        let frames: [(Frame, String)] = [
            (["type": "receipt", "chatId": chat, "generation": 0, "commandId": "c1", "givenToPi": false],
             #"{"chatId":"0f4b6a6e-0000-4000-8000-000000000002","commandId":"c1","generation":0,"givenToPi":false,"type":"receipt","v":1}"#),
            (["type": "session.event", "chatId": chat, "generation": 1, "seq": 2, "event": ["type": "agent_start"]],
             #"{"chatId":"0f4b6a6e-0000-4000-8000-000000000002","event":{"type":"agent_start"},"generation":1,"seq":2,"type":"session.event","v":1}"#),
            (["type": "stop.ack", "chatId": chat, "generation": 1, "requestKey": "stop:1", "confirmed": true, "cleanup": "confirmed"],
             #"{"chatId":"0f4b6a6e-0000-4000-8000-000000000002","cleanup":"confirmed","confirmed":true,"generation":1,"requestKey":"stop:1","type":"stop.ack","v":1}"#),
            (["type": "answer.ack", "chatId": chat, "questionId": "q1", "requestKey": "answer:q1", "status": "accepted"],
             #"{"chatId":"0f4b6a6e-0000-4000-8000-000000000002","questionId":"q1","requestKey":"answer:q1","status":"accepted","type":"answer.ack","v":1}"#),
            (["type": "rpc.res", "id": "files:1", "ok": false, "error": ["code": "not_found", "message": "No."]],
             #"{"error":{"code":"not_found","message":"No."},"id":"files:1","ok":false,"type":"rpc.res","v":1}"#),
            (replicate[0],
             #"{"chatId":"0f4b6a6e-0000-4000-8000-000000000002","data":"e30K","generation":1,"index":0,"last":true,"mode":"append","offset":0,"prefixSha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","type":"replicate","v":1}"#),
        ]
        for (frame, expected) in frames { XCTAssertEqual(try Wire.encode(frame), expected) }
    }

    func testChunksSplitBodies() {
        let parts = Wire.chunks(Data(repeating: 1, count: 2500), head: ["type": "file", "id": "f"], max: 1024)
        XCTAssertEqual(parts.map { $0["index"] as? Int }, [0, 1, 2])
        XCTAssertEqual(parts.map { $0["last"] as? Bool }, [false, false, true])
        XCTAssertEqual(parts.compactMap { Data(base64Encoded: $0["data"] as! String) }.reduce(0) { $0 + $1.count }, 2500)
        XCTAssertEqual(Wire.chunks(Data(), head: [:]).first?["data"] as? String, "")
    }
}
