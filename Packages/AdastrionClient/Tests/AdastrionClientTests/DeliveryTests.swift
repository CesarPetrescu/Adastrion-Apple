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

    /// N5: after a lost reply, a refused retry can't prove Core lacks the post. Its key and body stay,
    /// and new content waits apart until a send is confirmed or the composer is cleared.
    func testRefusedRetryAfterALostReplyKeepsThePostApart() throws {
        var d = PromptDraft()
        d.updateText("X", revision:nil)
        let key = d.key
        d.posting(try d.body(for:chat, controller:c, device:nil, running:true))
        d.lost()
        d.add("Y", pending:false, revision:nil)
        d.refused()
        XCTAssertEqual([d.key, d.text, d.heldText], [key, "X", "Y"])
        let retry = try d.body(for:chat, controller:c, device:nil, running:false)
        XCTAssertEqual(retry["clientId"] as? String, key)
        XCTAssertEqual(retry["behavior"] as? String, "steer")
        // An edit is a new message; content shared meanwhile still waits for a confirmed send.
        d.updateText("X2", revision:nil)
        d.add("Z", pending:false, revision:nil)
        XCTAssertEqual([d.text, d.heldText], ["X2", "Y\n\nZ"])
        d.posting(try d.body(for:chat, controller:c, device:nil, running:false))
        d.refused()
        XCTAssertNil(d.attempt)
        XCTAssertEqual(d.heldText, "Y\n\nZ")
        XCTAssertEqual(d.next(revision:nil)?.text, "Y\n\nZ")
        // Clearing the composer ends the wait.
        d.updateText("", revision:nil)
        XCTAssertEqual(d.text, "Y\n\nZ")
        XCTAssertNil(d.unresolved)
        // A relaunch can't know how a saved attempt ended either.
        var saved = PromptDraft()
        saved.updateText("S", revision:nil)
        saved.posting(try saved.body(for:chat, controller:c, device:nil, running:false))
        let origin = try Origin("https://example.invalid")
        var restored = try XCTUnwrap(DraftSnapshot(origin:origin, user:"u", client:"p", drafts:["c":saved])
            .restore(origin:origin, user:"u", client:"p")?["c"])
        restored.refused()
        XCTAssertEqual(restored.unresolved, saved.key)
        XCTAssertNotNil(restored.attempt)
    }

    /// B2: a replacing choice can't erase a held share: while content is held, it is added to what waits.
    func testReplaceNeverErasesAHeldShare() throws {
        var d = PromptDraft()
        d.updateText("X", revision:nil)
        d.posting(try d.body(for:chat, controller:c, device:nil, running:false))
        d.lost()
        d.add("Y", pending:false, revision:nil)
        d.updateText("X2", revision:nil)
        XCTAssertTrue(d.holds(pending:false))
        d.add("Choice", replace:true, pending:false, revision:nil)
        XCTAssertEqual([d.text, d.heldText], ["X2", "Y\n\nChoice"])
        // With nothing held, Replace replaces the composer.
        var open = PromptDraft()
        open.updateText("Typed", revision:nil)
        open.add("Choice", replace:true, pending:false, revision:nil)
        XCTAssertEqual(open.text, "Choice")
    }

    /// A restored Code message kept after control changed goes out under its first key and behaviour,
    /// with the current control fields.
    func testReviewKeepsTheKeyAndRefreshesControl() throws {
        let device = Record(["id":"mac", "online":true, "appleControl":true])
        let code = Record(["id":"c", "execution":["kind":"device", "deviceId":"mac", "controllerRevision":4]])
        var d = PromptDraft()
        d.updateText("Run it", revision:4)
        let first = try d.body(for:code, controller:c, device:device, running:true)
        d.posting(first)
        let origin = try Origin("https://example.invalid")
        var restored = try XCTUnwrap(DraftSnapshot(origin:origin, user:"u", client:"p", drafts:["c":d])
            .restore(origin:origin, user:"u", client:"p")?["c"])
        let moved = code.merging(["execution":code.execution.merging(["controllerRevision":6]).fields])
        XCTAssertThrowsError(try restored.control(for:moved, controller:c, device:device))
        restored.review(revision:6)
        XCTAssertEqual(restored.key, d.key)
        let again = try restored.body(for:moved, controller:c, device:device, running:false)
        XCTAssertEqual(again["clientId"] as? String, d.key)
        XCTAssertEqual(again["behavior"] as? String, "steer")
        XCTAssertEqual(again["expectedControllerRevision"] as? Int, 6)
        XCTAssertEqual(try restored.control(for:moved, controller:c, device:device)["expectedControllerRevision"] as? Int, 6)
    }

    /// A 409 request_key_reused: Core holds another message under the key. Held content stays apart and only
    /// an explicit new send (a new key) clears the conflict.
    func testReusedKeyNeedsANewSend() throws {
        var d = PromptDraft()
        d.updateText("X", revision:nil)
        let key = d.key
        d.posting(try d.body(for:chat, controller:c, device:nil, running:false))
        d.add("Y", pending:false, revision:nil)
        d.reused()
        d.refused()
        XCTAssertTrue(d.conflict)
        XCTAssertEqual([d.key, d.text, d.heldText], [key, "X", "Y"])
        // A relaunch keeps the refusal: Send stays off until Send as new.
        let origin = try Origin("https://example.invalid")
        let restored = try XCTUnwrap(DraftSnapshot(origin:origin, user:"u", client:"p", drafts:["c":d])
            .restore(origin:origin, user:"u", client:"p")?["c"])
        XCTAssertTrue(restored.conflict)
        XCTAssertEqual(restored.key, key)
        d.edit(revision:nil)
        XCTAssertFalse(d.conflict)
        XCTAssertNotEqual(d.key, key)
        XCTAssertEqual([d.text, d.heldText], ["X", "Y"])
        XCTAssertEqual(d.next(revision:nil)?.text, "Y")
    }

    /// #5: one limit for what a message carries, applied to the draft that receives new files.
    /// A Code message carries an uploaded text file by name, as any chat does.
    func testCodeMessageCarriesAnUploadedFile() throws {
        let device = Record(["id": "mac", "online": true, "appleControl": true])
        let code = Record(["id": "c", "execution": ["kind": "device", "deviceId": "mac", "controllerRevision": 4]])
        let controller = Controller(kind: "ios", id: "phone")
        var d = PromptDraft()
        d.add("Read it", files: [DraftFile(name: "notes.txt", data: Data("x".utf8), image: false)], pending: false, revision: 4)
        XCTAssertThrowsError(try d.body(for: code, controller: controller, device: device, running: false))
        d.files[0].uploadedName = "0a1b2c3d-notes.txt"
        let body = try d.body(for: code, controller: controller, device: device, running: false)
        XCTAssertEqual(body["attachments"] as? [String], ["0a1b2c3d-notes.txt"])
        XCTAssertEqual(body["expectedControllerRevision"] as? Int, 4)
    }

    func testAttachmentLimit() throws {
        let photo = DraftFile(name:"p.jpg", data:Data(count:4), image:true)
        let doc = DraftFile(name:"a.txt", data:Data(), image:false)
        XCTAssertNoThrow(try PromptDraft.limit(Array(repeating:photo, count:8) + Array(repeating:doc, count:10)))
        XCTAssertThrowsError(try PromptDraft.limit(Array(repeating:photo, count:9)))
        XCTAssertThrowsError(try PromptDraft.limit(Array(repeating:doc, count:11)))
        var d = PromptDraft()
        d.updateText("X", revision:nil)
        d.add("", files:[photo], pending:true, revision:nil)
        XCTAssertEqual(d.receiving(pending:true).count, 1)
        XCTAssertTrue(d.receiving(pending:false).isEmpty)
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
