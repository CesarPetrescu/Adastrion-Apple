// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import AdastrionClient

final class DraftFilesTests: XCTestCase {
    private let origin = try! Origin("https://core.invalid")
    private let client = UUID().uuidString
    private let chat = UUID().uuidString
    private var root: URL!

    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }
    override func tearDown() { DraftFolder.clear(root: root) }

    private func draft() -> PromptDraft {
        var d = PromptDraft()
        d.add("See attached", files: [DraftFile(name: "a.txt", data: Data("A".utf8), image: false)], pending: false, revision: nil)
        return d
    }

    /// The files come back only to the sign-in the snapshot names. A file that can't be read comes back missing: the
    /// draft keeps it and waits (a resend without it would be another message).
    func testFilesFollowTheSnapshotsOwner() throws {
        let folder = try XCTUnwrap(DraftFolder(root: root, client: client))
        let drafts = [chat: draft()]
        try folder.write(drafts)
        let snapshot = DraftSnapshot(origin: origin, user: "u", client: client, drafts: drafts)
        XCTAssertEqual(snapshot.restore(origin: origin, user: "u", client: client, files: folder)?[chat]?.files.map(\.data), [Data("A".utf8)])
        XCTAssertNil(snapshot.restore(origin: origin, user: "other", client: client, files: folder))
        XCTAssertEqual(snapshot.restore(origin: origin, user: "u", client: client)?[chat]?.unreadable, ["a.txt"])
        // the snapshot round-trips through JSON (Keychain)
        let decoded = try JSONDecoder().decode(DraftSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded.restore(origin: origin, user: "u", client: client, files: folder)?[chat]?.key, drafts[chat]?.key)
        folder.prune(keeping: nil)
        XCTAssertEqual(snapshot.restore(origin: origin, user: "u", client: client, files: folder)?[chat]?.unreadable, ["a.txt"])
        XCTAssertNil(DraftFolder(root: root, client: "../x"))
    }

    /// A save removes other sign-ins' folders; signing out removes all of it.
    func testPruneAndClear() throws {
        let old = try XCTUnwrap(DraftFolder(root: root, client: UUID().uuidString))
        try old.write([chat: draft()])
        let folder = try XCTUnwrap(DraftFolder(root: root, client: client))
        let drafts = [chat: draft()]
        try folder.write(drafts)
        folder.prune(keeping: DraftSnapshot(origin: origin, user: "u", client: client, drafts: drafts))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [client])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(client).appendingPathComponent(chat).path),
                       drafts[chat]?.files.map(\.id.uuidString))
        DraftFolder.clear(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    /// A group composer's draft keeps its text, key, reply and staged file; an empty one is not kept.
    func testGroupDrafts() throws {
        let staged = Record(["id": UUID().uuidString, "name": "plan.md", "state": "staged"])
        let reply = Record(["id": UUID().uuidString, "senderName": "Ana"])
        let groups = ["g": GroupDraft(text: "Hi", key: "k", reply: reply, staged: staged),
                      "h": GroupDraft(text: "  ", key: "k2", reply: reply, staged: nil)]
        let snapshot = try JSONDecoder().decode(DraftSnapshot.self, from: JSONEncoder().encode(
            DraftSnapshot(origin: origin, user: "u", client: client, drafts: [:], groups: groups)))
        let back = snapshot.restoreGroups(origin: origin, user: "u", client: client)
        XCTAssertEqual(Array(back.keys), ["g"])
        XCTAssertEqual([back["g"]?.text, back["g"]?.key, back["g"]?.replyTo(in: "g")?.text("senderName"), back["g"]?.file?.text("name")],
                       ["Hi", "k", "Ana", "plan.md"])
        XCTAssertTrue(snapshot.restoreGroups(origin: origin, user: "u", client: UUID().uuidString).isEmpty)
    }

    /// #11: a reply keeps only the other member's post id, name and first 200 characters, never the post or its files.
    func testGroupReplyKeepsOnlyAReference() throws {
        let post = Record(["id": UUID().uuidString, "roomId": "g", "senderName": "Ana", "senderId": "ana-id",
                           "body": String(repeating: "a", count: 200) + "PRIVATE TAIL",
                           "files": [["id": UUID().uuidString, "name": "salaries.xlsx"]]])
        let draft = GroupDraft(text: "Agreed", key: "k", reply: post, staged: nil)
        let json = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
        for secret in ["PRIVATE TAIL", "salaries", "ana-id"] { XCTAssertFalse(json.contains(secret), secret) }
        let back = try JSONDecoder().decode(GroupDraft.self, from: Data(json.utf8)).replyTo(in: "g")
        XCTAssertEqual([back?.id, back?.text("senderName"), back?.text("roomId")], [post.id, "Ana", "g"])
        XCTAssertEqual(back?.text("body").count, 200)
        // gone once the room shows it deleted, or a whole-room load lacks it; kept while older pages aren't loaded
        XCTAssertTrue(draft.replyGone(in: [post.merging(["deletedAt": "2026-12-14T00:00:00Z"])], complete: false))
        XCTAssertTrue(draft.replyGone(in: [], complete: true))
        XCTAssertFalse(draft.replyGone(in: [], complete: false))
        XCTAssertFalse(draft.replyGone(in: [post], complete: true))
    }
}
