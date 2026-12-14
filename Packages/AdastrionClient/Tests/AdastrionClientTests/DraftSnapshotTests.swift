// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class DraftSnapshotTests: XCTestCase {
    func testSessionAndRetryIdentity() throws {
        let origin = try Origin("https://example.invalid")
        var draft = PromptDraft()
        draft.updateText("Keep this draft",revision:9)
        draft.followUp = true
        let snapshot = DraftSnapshot(origin:origin,user:"one",client:"phone",drafts:["chat":draft])
        let copy = try JSONDecoder().decode(DraftSnapshot.self,from:JSONEncoder().encode(snapshot))
        let restored = try XCTUnwrap(copy.restore(origin:origin,user:"one",client:"phone")?["chat"])
        XCTAssertEqual(restored.key,draft.key)
        XCTAssertEqual(restored.text,draft.text)
        XCTAssertEqual(restored.revision,9)
        XCTAssertTrue(restored.followUp)
        XCTAssertNil(copy.restore(origin:origin,user:"two",client:"phone"))
        XCTAssertNil(copy.restore(origin:origin,user:"one",client:"new"))
        XCTAssertNil(try copy.restore(origin:Origin("https://other.invalid"),user:"one",client:"phone"))
    }
    func testNoPartialAttachmentDraftsOrEmptyDrafts() throws {
        let origin = try Origin("https://example.invalid")
        var draft = PromptDraft()
        draft.updateText("Read this file",revision:nil)
        draft.files = [DraftFile(name:"notes",data:Data([1,2]),image:false)]
        let snapshot = DraftSnapshot(origin:origin,user:"one",client:"phone",drafts:["a":draft,"b":PromptDraft()])
        // without its file (no DraftFolder here) the draft comes back waiting for it, never sent without it
        XCTAssertEqual(snapshot.restore(origin:origin,user:"one",client:"phone")?.mapValues(\.unreadable),["a":["notes"]])
        XCTAssertTrue(String(decoding:try JSONEncoder().encode(snapshot),as:UTF8.self).contains("Read this file"))
    }
}
