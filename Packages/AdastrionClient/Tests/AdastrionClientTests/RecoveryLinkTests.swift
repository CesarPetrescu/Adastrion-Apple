// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

final class RecoveryLinkTests: XCTestCase {
    private func json(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    }

    func testInterruptedSendReusesItsBody() throws {
        var outbox = Outbox()
        let first = outbox.body("chat", key: "k1") { ["text": "Hi", "clientId": "k1", "behavior": "steer"] }
        XCTAssertTrue(outbox.settle("chat", key: "k1", error: URLError(.networkConnectionLost)))
        XCTAssertEqual(outbox.pending, ["chat": "k1"])
        // The run ended meanwhile: a rebuilt body would drop "behavior" and Core would refuse the reused key.
        let retry = outbox.body("chat", key: "k1") { ["text": "Hi", "clientId": "k1"] }
        XCTAssertEqual(try json(retry), try json(first))
        XCTAssertFalse(outbox.settle("chat", key: "k1", error: nil))
        XCTAssertTrue(outbox.pending.isEmpty)
    }

    func testRefusalAndEditsDropTheAttempt() throws {
        var outbox = Outbox()
        _ = outbox.body("chat", key: "k1") { ["clientId": "k1"] }
        XCTAssertFalse(outbox.settle("chat", key: "k1", error: CoreError("Take control", status: 409)))
        XCTAssertTrue(outbox.pending.isEmpty)
        _ = outbox.body("chat", key: "k1") { ["clientId": "k1"] }
        XCTAssertTrue(outbox.settle("chat", key: "k1", error: CoreError("Bad gateway", status: 502)))
        XCTAssertTrue(outbox.settle("chat", key: "k1", error: CancellationError()))
        // An edited draft has a new key: it builds a new body and the old one is not resent.
        let edited = outbox.body("chat", key: "k2") { ["clientId": "k2"] }
        XCTAssertEqual(edited["clientId"] as? String, "k2")
        XCTAssertFalse(outbox.settle("chat", key: "k1", error: nil))
        XCTAssertEqual(outbox.pending, ["chat": "k2"])
    }

    func testNewPathReconnectsAndLabels() {
        var link = Link()
        link.update(satisfied: true, interfaces: ["wifi"])
        XCTAssertEqual(link.generation, 0)
        XCTAssertNil(link.label(connected: true))
        XCTAssertEqual(link.label(connected: false), "Reconnecting…")
        link.update(satisfied: true, interfaces: ["wifi"])
        XCTAssertEqual(link.generation, 0)
        link.update(satisfied: false, interfaces: [])
        XCTAssertEqual(link.label(connected: true), "Offline")
        XCTAssertEqual(link.generation, 0)
        link.update(satisfied: true, interfaces: ["wifi"])
        XCTAssertEqual(link.generation, 1)
        link.update(satisfied: true, interfaces: ["cellular"])
        XCTAssertEqual(link.generation, 2)
        XCTAssertTrue(link.online)
        link.update(satisfied: false, interfaces: [])
        link.update(satisfied: true, interfaces: [])
        XCTAssertEqual(link.generation, 3, "A new usable path may have no recognized interface")
        link.update(satisfied: true, interfaces: [])
        XCTAssertEqual(link.generation, 3)
    }
}

extension RecoveryLinkTests {
    func testUniversalCodeSessionLink() throws {
        let origin = try Origin("https://example.org")
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(try ChatLink("https://example.org/code/sessions/"+id,origin:origin),.existing(id))
        for bad in ["https://example.org.attacker.invalid/code/sessions/"+id,"https://example.org/code/sessions/"+id+"?send=1","https://example.org/code/sessions/%2e%2e"] {
            XCTAssertThrowsError(try ChatLink(bad,origin:origin))
        }
    }
}
