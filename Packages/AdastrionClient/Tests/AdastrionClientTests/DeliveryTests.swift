// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class DeliveryTests: XCTestCase {
    func testInputEchoDoesNotInvalidateAnAcknowledgment() throws {
        var draft = PromptDraft()
        draft.updateText("Hello", revision: 1)
        let pending = draft.key
        draft.updateText("Hello", revision: 2)
        XCTAssertEqual(pending, draft.key)
        XCTAssertEqual(draft.revision, 1)
        draft.updateText("Hello!", revision: 2)
        XCTAssertNotEqual(pending, draft.key)
        XCTAssertEqual(draft.revision, 1)
        draft.updateText("", revision: 2)
        draft.updateText("A new draft", revision: 3)
        XCTAssertEqual(draft.revision, 3)
    }
}

final class PendingDraftTests: XCTestCase {
    private let chat = Record(["id":"c"])
    private let c = Controller(kind:"ios", id:"a")

    /// #5: a share arriving while X is being delivered never joins X; it becomes the next draft alone.
    func testShareDuringDeliveryWaitsForTheNextDraft() throws {
        var d = PromptDraft()
        d.updateText("X", revision:nil)
        let key = d.key
        d.add("Y", pending:true, revision:nil)
        XCTAssertEqual(d.text, "X")
        XCTAssertEqual(d.key, key)
        d.posting(try d.body(for:chat, controller:c, device:nil, running:false))
        d.add("Z", files:[DraftFile(name:"a.txt", data:Data(), image:false)], pending:false, revision:nil)
        XCTAssertEqual(try d.body(for:chat, controller:c, device:nil, running:false)["text"] as? String, "X")
        let next = try XCTUnwrap(d.next(revision:nil))
        XCTAssertEqual(next.text, "Y\n\nZ")
        XCTAssertEqual(next.files.count, 1)
        XCTAssertNotEqual(next.key, key)
        XCTAssertNil(next.attempt)
        // Refused: Core saved nothing, so held content joins the open draft.
        d.refused()
        XCTAssertEqual(d.text, "X\n\nY\n\nZ")
        XCTAssertFalse(d.holding)
    }

    /// #19: an uncertain send retries by itself a bounded number of times.
    func testUncertainSendBacksOffThenStops() {
        var outbox = Outbox()
        _ = outbox.body("c", key:"k1") { ["clientId":"k1"] }
        XCTAssertTrue(outbox.settle("c", key:"k1", error:URLError(.timedOut)))
        XCTAssertNil(outbox.backoff("c", key:"other"))
        XCTAssertEqual((0..<4).map { _ in outbox.backoff("c", key:"k1") }, [2, 4, 8, nil])
        XCTAssertEqual(outbox.pending, ["c":"k1"])
        outbox.forget("c")
        XCTAssertTrue(outbox.pending.isEmpty)
    }

    /// #20: a relaunch restores the attempted behaviour, including its absence, with the same key.
    func testRelaunchRepeatsTheAttemptedPayload() throws {
        let origin = try Origin("https://example.invalid")
        var steer = PromptDraft(), plain = PromptDraft()
        steer.updateText("Steer", revision:nil)
        plain.updateText("Plain", revision:nil)
        steer.posting(try steer.body(for:chat, controller:c, device:nil, running:true))
        plain.posting(try plain.body(for:chat, controller:c, device:nil, running:false))
        let snapshot = DraftSnapshot(origin:origin, user:"u", client:"p", drafts:["s":steer, "p":plain])
        let restored = try XCTUnwrap(JSONDecoder().decode(DraftSnapshot.self, from:JSONEncoder().encode(snapshot))
            .restore(origin:origin, user:"u", client:"p"))
        let s = try XCTUnwrap(restored["s"]).body(for:chat, controller:c, device:nil, running:false)
        let p = try XCTUnwrap(restored["p"]).body(for:chat, controller:c, device:nil, running:true)
        XCTAssertEqual(s["behavior"] as? String, "steer")
        XCTAssertEqual(s["clientId"] as? String, steer.key)
        XCTAssertNil(p["behavior"])
        XCTAssertEqual(p["clientId"] as? String, plain.key)
        // An edit is a new message: the run state decides again.
        var edited = try XCTUnwrap(restored["s"])
        edited.updateText("Steer!", revision:nil)
        XCTAssertNil(try edited.body(for:chat, controller:c, device:nil, running:false)["behavior"])
    }

    /// #31: a generated choice fills an empty composer, appends or replaces on request,
    /// and leaves a posted draft's key alone.
    func testGeneratedChoice() throws {
        var d = PromptDraft()
        d.add("Yes", pending:false, revision:nil)
        XCTAssertEqual(d.text, "Yes")
        d.add("Also", pending:false, revision:nil)
        XCTAssertEqual(d.text, "Yes\n\nAlso")
        d.add("No", replace:true, pending:false, revision:nil)
        XCTAssertEqual(d.text, "No")
        d.posting(try d.body(for:chat, controller:c, device:nil, running:false))
        let key = d.key
        d.add("Maybe", replace:true, pending:false, revision:nil)
        XCTAssertEqual(d.key, key)
        XCTAssertEqual(d.text, "No")
        XCTAssertEqual(d.next(revision:nil)?.text, "Maybe")
    }
}
