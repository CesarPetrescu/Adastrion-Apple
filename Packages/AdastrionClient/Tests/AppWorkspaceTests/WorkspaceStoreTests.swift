// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import AdastrionClient

/// Core as a table of answers. A prompt's reply can be lost after Core recorded it,
/// and one path can be held until the test lets it go.
private final class Core: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var answers: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var lose = 0
    nonisolated(unsafe) static var prompts: [(chat: String, body: [String: Any])] = []
    nonisolated(unsafe) static var held: String?
    nonisolated(unsafe) static var gate = DispatchSemaphore(value: 0)
    nonisolated(unsafe) static var log: [String] = []

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        answers = ["GET /api/projects": (200, #"{"projects":[]}"#), "GET /api/models": (200, #"{"models":[]}"#),
                   "GET /api/code/status": (200, #"{"enabled":false}"#)]
        lose = 0; prompts = []; held = nil; gate = DispatchSemaphore(value: 0); log = []
    }
    static func count(_ route: String) -> Int { lock.lock(); defer { lock.unlock() }; return log.filter { $0 == route }.count }
    static func answer(_ route: String, _ status: Int, _ body: String) { lock.lock(); answers[route] = (status, body); lock.unlock() }
    static func sent(_ chat: String) -> [String?] {
        lock.lock(); defer { lock.unlock() }
        return prompts.filter { $0.chat == chat }.map { $0.body["clientId"] as? String }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
        }
        Self.lock.lock()
        Self.log.append("\(request.httpMethod ?? "GET") \(url.path)")
        var (status, body) = Self.answers["\(request.httpMethod ?? "GET") \(url.path)"] ?? (404, #"{"error":"not_found","message":"Not found."}"#)
        var lost = false
        if url.path.hasSuffix("/prompt") {
            Self.prompts.append((url.pathComponents[3], (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]))
            if Self.lose > 0 { Self.lose -= 1; lost = true }
            if (status, body) == (404, #"{"error":"not_found","message":"Not found."}"#) { (status, body) = (202, #"{"ok":true,"commandId":"1"}"#) }
        }
        let hold = Self.held == url.path
        if hold { Self.held = nil }
        let gate = Self.gate
        Self.lock.unlock()
        let reply = { [self] in
            if lost { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if hold { DispatchQueue.global().async { gate.wait(); reply() } } else { reply() }
    }
}

private final class Keychain { var saved: DraftSnapshot? }

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    nonisolated override func setUp() { Core.reset() }

    private func workspace(client: String = "phone") throws -> Workspace {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Core.self]
        return Workspace(api: CoreAPI(origin: try Origin("https://core.invalid"), configuration: config),
                         account: Record(["id": "me"]), controller: Controller(kind: "ios", id: client))
    }
    /// A workspace that keeps its drafts: the snapshot in `keychain`, the files under `root`. With `restore`, it starts
    /// from the snapshot `keychain` holds, as at a launch.
    private func persisting(_ root: URL, _ client: String, _ keychain: Keychain, _ chats: [Record], restore: Bool = false) throws -> Workspace {
        let w = try workspace(client: client)
        w.storeDrafts = { keychain.saved = $0; return true }
        w.draftFiles = DraftFolder(root: root, client: client)
        w.chats = chats
        w.connected = true
        if restore, let saved = keychain.saved { w.restoreDrafts(saved) } else { w.keepDrafts(true) }
        return w
    }
    private func type(_ text: String, _ chat: Record, in w: Workspace) {
        w.typeMessage(text, in: chat, editor: w.composerEpoch[chat.id, default: 0])
    }
    private func eventually(_ seconds: Double = 5, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// A draft's files, and a file held beside a message whose reply was lost, come back after a relaunch: the held one
    /// still held under the same key. The resend repeats the same body; a confirmed send and clearing remove the files.
    /// A group composer's text, key and staged file come back too.
    func testAttachmentAndGroupDraftsSurviveARelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { DraftFolder.clear(root: root) }
        let client = UUID().uuidString, id = UUID().uuidString, group = UUID().uuidString
        let chat = Record(["id": id])
        var keychain: DraftSnapshot?
        func open() throws -> Workspace {
            let w = try workspace(client: client)
            w.storeDrafts = { keychain = $0; return true }
            w.draftFiles = DraftFolder(root: root, client: client)
            w.chats = [chat]
            w.connected = true
            return w
        }
        func stored() -> [String] {
            (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.split(separator: "/").count == 3 }
        }
        Core.answer("POST /api/chats/\(id)/uploads", 200, #"{"files":[{"name":"0a1b2c3d-notes.txt"}]}"#)
        Core.lose = 1
        let first = try open()
        first.keepDrafts(true)
        type("Look", chat, in: first)
        try first.attach(DraftFile(name: "Photo.jpg", data: Data([1, 2, 3]), image: true), to: chat)
        try first.attach(DraftFile(name: "notes.txt", data: Data("hello".utf8), image: false), to: chat)
        await first.send(chat)
        let key = try XCTUnwrap(first.drafts[id]?.key)
        try first.attach(DraftFile(name: "Later.jpg", data: Data([9]), image: true), to: chat)
        first.groupDrafts[group] = GroupDraft(text: "To the group", key: key, reply: nil,
                                              staged: Record(["id": UUID().uuidString, "name": "plan.txt", "state": "staged"]))
        first.flushDrafts()
        first.retire()
        XCTAssertEqual(stored().count, 3)

        let second = try open()
        second.restoreDrafts(try XCTUnwrap(keychain))
        let draft = try XCTUnwrap(second.drafts[id])
        XCTAssertEqual([draft.key, draft.unresolved, draft.text], [key, key, "Look"])
        XCTAssertEqual(draft.files.map(\.data), [Data([1, 2, 3]), Data("hello".utf8)])
        XCTAssertEqual(draft.files.map(\.uploadedName), [nil, "0a1b2c3d-notes.txt"])
        XCTAssertEqual(draft.heldFiles.map(\.name), ["Later.jpg"])
        XCTAssertTrue(draft.holds(pending: false))
        XCTAssertEqual(second.groupDrafts[group]?.text, "To the group")
        XCTAssertEqual(second.groupDrafts[group]?.file?.text("name"), "plan.txt")
        await second.send(chat)
        let posts = Core.prompts.filter { $0.chat == id }.map(\.body)
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[1]["clientId"] as? String, key)
        XCTAssertEqual(posts[1]["attachments"] as? [String], posts[0]["attachments"] as? [String])
        XCTAssertEqual((posts[1]["images"] as? [[String: Any]])?.count, 1)
        // confirmed: the held photo is the next draft, and only its file stays
        second.flushDrafts()
        XCTAssertEqual(second.drafts[id]?.files.map(\.name), ["Later.jpg"])
        XCTAssertEqual(stored().count, 1)
        second.edit(chat) { $0 = PromptDraft() }
        second.groupDrafts[group] = GroupDraft(text: "", key: UUID().uuidString, reply: nil, staged: nil)
        second.flushDrafts()
        XCTAssertEqual(stored(), [])
        XCTAssertEqual(try XCTUnwrap(keychain).restoreGroups(origin: second.api.origin, user: "me", client: client).count, 0)
    }

    /// Review #2: a draft file that can't be written (a full disk) leaves the last good snapshot and every file it names
    /// as they were. The change stays dirty and goes through once the write works.
    func testFailedDraftSaveKeepsTheLastGoodSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { DraftFolder.clear(root: root) }
        let client = UUID().uuidString, a = Record(["id": UUID().uuidString]), b = Record(["id": UUID().uuidString])
        let group = UUID().uuidString, keychain = Keychain()
        let w = try persisting(root, client, keychain, [a, b])
        type("A", a, in: w)
        try w.attach(DraftFile(name: "a.jpg", data: Data([1]), image: true), to: a)
        w.groupDrafts[group] = GroupDraft(text: "To the group", key: UUID().uuidString, reply: nil, staged: nil)
        w.flushDrafts()
        // a file stands where chat b's folder goes, so its photo can't be written
        let blocker = root.appendingPathComponent(client).appendingPathComponent(b.id)
        XCTAssertTrue(FileManager.default.createFile(atPath: blocker.path, contents: Data()))
        type("B", b, in: w)
        try w.attach(DraftFile(name: "b.jpg", data: Data([2]), image: true), to: b)
        w.flushDrafts()
        XCTAssertNotNil(w.error)
        XCTAssertTrue(w.keepsTextDrafts)
        let folder = try XCTUnwrap(DraftFolder(root: root, client: client))
        let kept = try XCTUnwrap(keychain.saved).restore(origin: w.api.origin, user: "me", client: client, files: folder)
        XCTAssertEqual(kept?[a.id]?.files.map(\.data), [Data([1])])
        XCTAssertNil(kept?[b.id])
        XCTAssertEqual(keychain.saved?.restoreGroups(origin: w.api.origin, user: "me", client: client)[group]?.text, "To the group")
        try FileManager.default.removeItem(at: blocker)
        w.flushDrafts()
        let saved = keychain.saved?.restore(origin: w.api.origin, user: "me", client: client, files: folder)
        XCTAssertEqual(saved?[b.id]?.files.map(\.data), [Data([2])])
        XCTAssertEqual(saved?[a.id]?.files.map(\.data), [Data([1])])
    }

    /// Review #4: a held file that can't be read at restore keeps its draft, which waits (no send) and names it. Saving
    /// an unrelated edit never prunes it, and once it can be read again the draft goes out under its first key.
    func testUnreadableHeldFileWaitsAndIsNeverPruned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { DraftFolder.clear(root: root) }
        let client = UUID().uuidString, chat = Record(["id": UUID().uuidString]), other = Record(["id": UUID().uuidString])
        let keychain = Keychain()
        Core.lose = 1
        let first = try persisting(root, client, keychain, [chat, other])
        type("Look", chat, in: first)
        await first.send(chat)
        let key = try XCTUnwrap(first.drafts[chat.id]?.key)
        let later = DraftFile(name: "Later.jpg", data: Data([9]), image: true)
        try first.attach(later, to: chat)
        first.flushDrafts()
        first.retire()
        // a directory stands where the held photo was: it can't be read at the next launch
        let path = root.appendingPathComponent(client).appendingPathComponent(chat.id).appendingPathComponent(later.id.uuidString)
        let away = root.appendingPathExtension("away")
        defer { try? FileManager.default.removeItem(at: away) }
        try FileManager.default.moveItem(at: path, to: away)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let second = try persisting(root, client, keychain, [chat, other], restore: true)
        XCTAssertEqual(second.drafts[chat.id]?.key, key)
        XCTAssertEqual(second.drafts[chat.id]?.unreadable, ["Later.jpg"])
        await second.send(chat)
        XCTAssertEqual(Core.sent(chat.id), [key])
        type("Unrelated", other, in: second)
        second.flushDrafts()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: away, to: path)
        second.reloadDraftFiles()
        XCTAssertEqual(second.drafts[chat.id]?.unreadable, [])
        XCTAssertEqual(second.drafts[chat.id]?.heldFiles.map(\.data), [Data([9])])
        await second.send(chat)
        XCTAssertEqual(Core.sent(chat.id), [key, key])
        XCTAssertEqual(second.drafts[chat.id]?.files.map(\.name), ["Later.jpg"])
    }

    /// Review #5: another controller takes the Code session while the first of two files uploads. The second file is
    /// never uploaded and nothing is posted.
    func testCodeUploadStopsWhenControlChanges() async throws {
        let (w, chat) = try codeWorkspace()
        Core.answer("POST /api/chats/c/uploads", 200, #"{"files":[{"name":"0a1b2c3d-one.txt"}]}"#)
        type("Read these", chat, in: w)
        try w.attach(DraftFile(name: "one.txt", data: Data("1".utf8), image: false), to: chat)
        try w.attach(DraftFile(name: "two.txt", data: Data("2".utf8), image: false), to: chat)
        Core.held = "/api/chats/c/uploads"
        let sending = Task { await w.send(chat) }
        await eventually { Core.count("POST /api/chats/c/uploads") == 1 }
        let moved = chat.execution.merging(["controllerRevision": 4, "controller": ["kind": "macos", "id": "other"]])
        w.chats = [chat.merging(["execution": moved.fields])]
        Core.gate.signal()
        await sending.value
        XCTAssertEqual(Core.count("POST /api/chats/c/uploads"), 1)
        XCTAssertEqual(Core.sent("c"), [])
        XCTAssertNotNil(w.error)
    }

    /// Review #7: a group message sent from a view that has closed still settles its saved draft, at once; a late
    /// staging result joins the saved draft of its key and no other.
    func testGroupSendAndStagingSettleWithoutTheirView() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { DraftFolder.clear(root: root) }
        let client = UUID().uuidString, keychain = Keychain(), g = UUID().uuidString
        let room = Record(["id": g, "can": ["post": true]])
        let w = try persisting(root, client, keychain, [])
        let key = UUID().uuidString
        w.groupDrafts[g] = GroupDraft(text: "Hello", key: key, reply: nil, staged: nil)
        w.flushDrafts()
        XCTAssertEqual(keychain.saved?.restoreGroups(origin: w.api.origin, user: "me", client: client)[g]?.text, "Hello")
        Core.answer("POST /api/rooms/\(g)/messages", 200, #"{"message":{"id":"\#(UUID().uuidString)","roomId":"\#(g)"}}"#)
        try await w.sendGroup(room, text: "Hello", reply: nil, file: nil, key: key)
        XCTAssertNil(w.groupDrafts[g])
        XCTAssertEqual(keychain.saved?.restoreGroups(origin: w.api.origin, user: "me", client: client).count, 0)
        Core.answer("POST /api/rooms/\(g)/files", 200, #"{"files":[{"id":"\#(UUID().uuidString)","roomId":"\#(g)","state":"staged","name":"plan.txt"}]}"#)
        let next = UUID().uuidString
        w.groupDrafts[g] = GroupDraft(text: "Next", key: next, reply: nil, staged: nil)
        let joined = try await w.stageGroupFile(DraftFile(name: "plan.txt", data: Data("p".utf8), image: false), in: g, draftKey: next)
        XCTAssertEqual(joined?.key, w.groupDrafts[g]?.key)
        XCTAssertEqual([w.groupDrafts[g]?.text, w.groupDrafts[g]?.file?.text("name")], ["Next", "plan.txt"])
        let stale = try await w.stageGroupFile(DraftFile(name: "old.txt", data: Data("o".utf8), image: false), in: g, draftKey: next)
        XCTAssertNil(stale)
        XCTAssertEqual(w.groupDrafts[g]?.file?.text("name"), "plan.txt")
    }

    /// Verify round: a group send with no answer keeps its key and reply target when the room then shows the target
    /// deleted, so a retry replays it rather than posting a second copy; the saved reply keeps none of the post. An
    /// upload that finishes after its draft was sent (cleared) does not bring a draft back.
    func testUncertainGroupSendKeepsItsKeyAndLateUploadsStayOut() async throws {
        let w = try workspace()
        let g = UUID().uuidString, room = Record(["id": g, "can": ["post": true]])
        let post = Record(["id": UUID().uuidString, "roomId": g, "senderName": "Ana", "body": "Lunch?"])
        let key = UUID().uuidString
        w.groupDrafts[g] = GroupDraft(text: "Agreed", key: key, reply: post, staged: nil)
        XCTAssertEqual(w.groupDrafts[g]?.replyTo(in: g)?.text("body"), "")
        Core.answer("POST /api/rooms/\(g)/messages", 502, #"{"error":"bad_gateway","message":"Core is restarting."}"#)
        do { try await w.sendGroup(room, text: "Agreed", reply: post, file: nil, key: key); XCTFail("sent") } catch {}
        let deleted = Record(["id": post.id, "roomId": g, "deletedAt": "2026-12-14T00:00:00Z"])
        XCTAssertNil(w.settleGroupReply(g, messages: [deleted], complete: true))
        XCTAssertEqual([w.groupDrafts[g]?.key, w.groupDrafts[g]?.replyID], [key, post.id])
        Core.answer("POST /api/rooms/\(g)/messages", 404, #"{"error":"not_found","message":"The message you reply to was not found."}"#)
        do { try await w.sendGroup(room, text: "Agreed", reply: post, file: nil, key: key); XCTFail("sent") } catch {}
        // Core answered: the key was not taken, so the draft loses the reply target under a new key
        XCTAssertNil(w.groupDrafts[g]?.replyID)
        XCTAssertNotEqual(w.groupDrafts[g]?.key, key)

        let other = UUID().uuidString
        Core.answer("POST /api/rooms/\(other)/files", 200, #"{"files":[{"id":"\#(UUID().uuidString)","roomId":"\#(other)","state":"staged","name":"late.txt"}]}"#)
        Core.held = "/api/rooms/\(other)/files"
        let staging = Task { try await w.stageGroupFile(DraftFile(name: "late.txt", data: Data("l".utf8), image: false), in: other, draftKey: UUID().uuidString) }
        await eventually { Core.count("POST /api/rooms/\(other)/files") == 1 }
        w.groupDrafts[other] = nil
        Core.gate.signal()
        let joined = try await staging.value
        XCTAssertNil(joined)
        XCTAssertNil(w.groupDrafts[other])
    }

    /// Review #6 and #11: Core's sweep removed the staged file, so the draft keeps its text and loses the file, with the
    /// expiry line. A reply target Core refuses (404), or a refreshed room shows deleted, leaves the draft too.
    func testGroupDraftLosesAnExpiredFileOrAGoneReply() async throws {
        let w = try workspace()
        let g = UUID().uuidString, room = Record(["id": g, "can": ["post": true]])
        let file = Record(["id": UUID().uuidString, "roomId": g, "state": "staged", "uploaderId": "me", "name": "plan.txt"])
        let key = UUID().uuidString
        w.groupDrafts[g] = GroupDraft(text: "See plan", key: key, reply: nil, staged: file)
        Core.answer("POST /api/rooms/\(g)/messages", 400, #"{"error":"invalid_input","message":"Upload the files to this chat first."}"#)
        do {
            try await w.sendGroup(room, text: "See plan", reply: nil, file: file, key: key)
            XCTFail("sent")
        } catch { XCTAssertEqual(error.localizedDescription, "The attached file expired. Attach it again.") }
        XCTAssertEqual(w.groupDrafts[g]?.text, "See plan")
        XCTAssertNil(w.groupDrafts[g]?.file)
        XCTAssertNotEqual(w.groupDrafts[g]?.key, key)

        let post = Record(["id": UUID().uuidString, "roomId": g, "senderName": "Ana", "body": "Lunch?"])
        let answer = UUID().uuidString
        w.groupDrafts[g] = GroupDraft(text: "Agreed", key: answer, reply: post, staged: nil)
        Core.answer("POST /api/rooms/\(g)/messages", 404, #"{"error":"not_found","message":"The message you reply to was not found."}"#)
        try? await w.sendGroup(room, text: "Agreed", reply: w.groupDrafts[g]?.replyTo(in: g), file: nil, key: answer)
        XCTAssertNil(w.groupDrafts[g]?.replyID)
        XCTAssertEqual(w.groupDrafts[g]?.text, "Agreed")

        w.groupDrafts[g] = GroupDraft(text: "Agreed", key: UUID().uuidString, reply: post, staged: nil)
        XCTAssertNil(w.settleGroupReply(g, messages: [post], complete: true))
        XCTAssertNotNil(w.settleGroupReply(g, messages: [post.merging(["deletedAt": "2026-12-14T00:00:00Z"])], complete: false))
        XCTAssertNil(w.groupDrafts[g]?.replyID)
        w.groupDrafts[g] = GroupDraft(text: "Agreed", key: UUID().uuidString, reply: post, staged: nil)
        w.settleGroupReply(g, messages: [], complete: false, lost: true)
        XCTAssertNil(w.groupDrafts[g]?.replyID)
    }

    /// N3: sign-out ends a timed retry at once, and a send from an ended session posts nothing.
    func testSignOutStopsScheduledRetries() async throws {
        Core.lose = 2
        let kept = try workspace(), ended = try workspace()
        let a = Record(["id": "a"]), b = Record(["id": "b"])
        for (w, chat) in [(kept, a), (ended, b)] {
            w.chats = [chat]
            w.connected = true
            type("X", chat, in: w)
            await w.send(chat)
        }
        var active = true
        ended.signedIn = { active }
        active = false
        ended.retire()
        XCTAssertTrue(ended.outbox.pending.isEmpty)
        // The first retry comes after 2 s: the session still signed in sends it, the ended one doesn't.
        await eventually { Core.sent("a").count == 2 }
        XCTAssertEqual(Core.sent("a").count, 2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(Core.sent("b").count, 1)
        ended.chats = [b]
        type("Y", b, in: ended)
        await ended.send(b)
        XCTAssertEqual(Core.sent("b").count, 1)
    }

    /// N4: a membership check that a newer list overtook can't remove the chat or its draft.
    func testLateMembershipCheckKeepsAChatThatCameBack() async throws {
        let w = try workspace()
        let chat = Record(["id": "c", "title": "Shared"])
        w.chats = [chat]
        type("draft", chat, in: w)
        Core.answer("GET /api/chats", 200, #"{"chats":[]}"#)
        Core.held = "/api/chats/c"
        await w.refresh()
        Core.answer("GET /api/chats", 200, #"{"chats":[{"id":"c","title":"Shared"}]}"#)
        await w.refresh()
        Core.gate.signal()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(w.chats.map(\.id), ["c"])
        XCTAssertEqual(w.drafts["c"]?.text, "draft")
        // A check nothing overtook still removes a chat that stays missing.
        Core.answer("GET /api/chats", 200, #"{"chats":[]}"#)
        await w.refresh()
        await eventually { w.chats.isEmpty }
        XCTAssertTrue(w.chats.isEmpty)
        XCTAssertNil(w.drafts["c"])
    }

    /// N5: Core refuses the retry of a message whose reply was lost before it looks up the key.
    /// The message keeps its key and body, and a share stays apart until a send is confirmed.
    func testRefusedRetryKeepsTheUnconfirmedMessageApart() async throws {
        Core.lose = 1
        let w = try workspace()
        let chat = Record(["id": "c"])
        w.chats = [chat]
        type("X", chat, in: w)
        let key = try XCTUnwrap(w.drafts["c"]).key
        await w.send(chat)
        w.queueDraft(chat, text: "Y")
        Core.answer("POST /api/chats/c/prompt", 400, #"{"error":"unknown_attachment","message":"An attachment is missing."}"#)
        await w.send(chat)
        var draft = try XCTUnwrap(w.drafts["c"])
        XCTAssertEqual(Core.sent("c"), [key, key])
        XCTAssertEqual([draft.key, draft.text, draft.heldText], [key, "X", "Y"])
        XCTAssertNotNil(draft.attempt)
        // Editing makes a new message. The share still waits for a confirmed send.
        type("X, edited", chat, in: w)
        draft = try XCTUnwrap(w.drafts["c"])
        XCTAssertEqual([draft.text, draft.heldText], ["X, edited", "Y"])
        Core.answer("POST /api/chats/c/prompt", 202, #"{"ok":true,"commandId":"2"}"#)
        await w.send(chat)
        XCTAssertEqual(Core.sent("c").count, 3)
        XCTAssertEqual(w.drafts["c"]?.text, "Y")
    }

    private func codeWorkspace() throws -> (Workspace, Record) {
        let w = try workspace()
        w.codeEnabled = true
        w.devices = [Record(["id": "pc", "online": true, "appleControl": true])]
        w.folders = [Record(["id": "repo", "deviceId": "pc", "appControl": true])]
        let chat = Record(["id": "c", "execution": ["kind": "device", "deviceId": "pc", "workspaceId": "repo",
                                                    "connection": "online", "controllerRevision": 3]])
        w.chats = [chat]
        return (w, chat)
    }
    private func session(_ w: Workspace, _ connection: String) {
        w.receive(Record(["type": "code.session.updated", "chatId": "c", "connection": connection, "queue": [String]()]))
    }

    /// #19 and B5: a retry that found the computer away goes out once when its session is back.
    /// Other failures keep their backoff: session updates don't send them.
    func testCodeRetryResumesOnceWhenTheComputerReturns() async throws {
        Core.lose = 1
        let (w, chat) = try codeWorkspace()
        type("X", chat, in: w)
        let key = try XCTUnwrap(w.drafts["c"]).key
        await w.send(chat)
        session(w, "online")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Core.sent("c"), [key], "a lost reply waits for its backoff")
        session(w, "offline")
        await w.resend()
        XCTAssertEqual(Core.sent("c"), [key])
        session(w, "online")
        await eventually { Core.sent("c").count == 2 }
        XCTAssertEqual(Core.sent("c"), [key, key])
        await eventually { w.drafts["c"] == nil }
        XCTAssertNil(w.drafts["c"])
        session(w, "online")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Core.sent("c").count, 2)
    }

    /// Edge case 1: a draft edited while its retry waits for the computer is not sent by that retry.
    func testWaitingRetryNeverSendsNewText() async throws {
        Core.lose = 1
        let (w, chat) = try codeWorkspace()
        type("X", chat, in: w)
        await w.send(chat)
        session(w, "offline")
        await w.resend()
        type("X, changed", chat, in: w)
        session(w, "online")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Core.sent("c").count, 1)
        XCTAssertEqual(w.drafts["c"]?.text, "X, changed")
    }

    /// A real 409 request_key_reused: Send stays off; Send as new takes a new key, and a held share follows.
    func testReusedKeyOffersSendAsNew() async throws {
        let w = try workspace()
        let chat = Record(["id": "c"])
        w.chats = [chat]
        type("X", chat, in: w)
        let key = try XCTUnwrap(w.drafts["c"]).key
        Core.answer("POST /api/chats/c/prompt", 409, #"{"error":"request_key_reused","message":"Use a new message ID for different content."}"#)
        await w.send(chat)
        w.queueDraft(chat, text: "Y")
        XCTAssertEqual(w.drafts["c"]?.conflict, true)
        await w.send(chat)
        XCTAssertEqual(Core.sent("c"), [key])
        Core.answer("POST /api/chats/c/prompt", 202, #"{"ok":true,"commandId":"2"}"#)
        await w.sendAsNew(chat)
        let sent = Core.sent("c")
        XCTAssertEqual(sent.count, 2)
        XCTAssertNotEqual(sent.last, key)
        XCTAssertEqual(w.drafts["c"]?.text, "Y")
    }

    /// #5: a picker file that finishes during a send waits for the next draft, within that draft's limits.
    func testPickerFileWaitsForTheNextDraft() throws {
        let w = try workspace()
        let chat = Record(["id": "c"])
        w.chats = [chat]
        type("X", chat, in: w)
        let key = try XCTUnwrap(w.drafts["c"]).key
        w.sending.insert("c")
        let photo = DraftFile(name: "Photo.jpg", data: Data(count: 8), image: true)
        for _ in 0..<8 { try w.attach(photo, to: chat) }
        XCTAssertThrowsError(try w.attach(photo, to: chat))
        let draft = try XCTUnwrap(w.drafts["c"])
        XCTAssertEqual(draft.key, key)
        XCTAssertTrue(draft.files.isEmpty)
        XCTAssertEqual(draft.heldFiles.count, 8)
        XCTAssertEqual(draft.next(revision: nil)?.files.count, 8)
    }

    func testOlderReloadCannotUndoANewerHistoryResponse() async throws {
        let w = try workspace()
        let chat = Record(["id": "c", "title": "Shared"])
        w.open(chat)
        type("unsent", chat, in: w)
        Core.held = "/api/chats/c"
        let late = Task { await w.load("c") } // the stub captured a 404
        await eventually { Core.count("GET /api/chats/c") == 1 }
        Core.answer("GET /api/chats/c", 200, #"{"chat":{"id":"c","title":"Shared"},"messages":[{"entryId":"m","message":{"role":"user","content":"Hello"}}]}"#)
        await w.load("c")
        Core.gate.signal()
        await late.value
        XCTAssertEqual(w.selected, "c")
        XCTAssertEqual(w.drafts["c"]?.text, "unsent")
        XCTAssertEqual(w.timeline.posts.map(\.text), ["Hello"])
        XCTAssertNil(w.error)

        Core.answer("GET /api/chats/c", 404, #"{"error":"not_found","message":"Removed."}"#)
        await w.load("c")
        XCTAssertNil(w.selected)
        XCTAssertNil(w.drafts["c"])
    }

    func testRefreshKeepsNewerLiveController() async throws {
        let (w, _) = try codeWorkspace()
        Core.answer("GET /api/chats", 200, #"{"chats":[{"id":"c","execution":{"kind":"device","controllerRevision":3,"connection":"online"}}]}"#)
        Core.held = "/api/chats"
        let late = Task { await w.refresh() }
        await eventually { Core.count("GET /api/chats") == 1 }
        w.receive(Record(["type": "code.session.updated", "chatId": "c", "controllerRevision": 4,
                          "connection": "offline", "controller": ["kind": "macos", "id": "studio"]]))
        Core.gate.signal()
        await late.value
        let live = try XCTUnwrap(w.chats.first).execution
        XCTAssertEqual(live.number("controllerRevision"), 4)
        XCTAssertEqual(live.text("connection"), "offline")
        XCTAssertEqual(live.object("controller").id, "studio")

        // A server without control revisions still needs to show a signed-out device.
        Core.answer("GET /api/chats", 200, #"{"chats":[{"id":"c","execution":{"kind":"device","connection":"revoked"}}]}"#)
        await w.refresh()
        XCTAssertEqual(w.chats.first?.execution.text("connection"), "revoked")
    }

    func testRetireDropsAnInFlightList() async throws {
        let w = try workspace()
        Core.answer("GET /api/chats", 200, #"{"chats":[{"id":"c","title":"Shared"}]}"#)
        Core.held = "/api/chats"
        let late = Task { await w.refresh() }
        await eventually { Core.count("GET /api/chats") == 1 }
        w.retire()
        Core.gate.signal()
        await late.value
        XCTAssertTrue(w.chats.isEmpty)
    }

    func testOlderPageCannotOvertakeActiveReload() async throws {
        let w = try workspace()
        w.open(Record(["id":"c"]))
        w.timeline.page(Record(["older":true, "messages":[["entryId":"m", "message":["role":"user", "content":"First"]]]]))
        Core.answer("GET /api/chats/c", 200, #"{"chat":{"id":"c"},"messages":[{"entryId":"n","message":{"role":"user","content":"Latest"}}]}"#)
        Core.held = "/api/chats/c"
        let reload = Task { await w.load("c") }
        await eventually { Core.count("GET /api/chats/c") == 1 }
        await w.load("c", older: true)
        XCTAssertEqual(Core.count("GET /api/chats/c"), 1)
        XCTAssertTrue(w.historyLoading)
        Core.gate.signal()
        await reload.value
        XCTAssertEqual(w.timeline.posts.map(\.text), ["Latest"])
        XCTAssertFalse(w.historyLoading)
    }

    func testReopeningChatInvalidatesPreviousManualReload() async throws {
        let w = try workspace()
        let chat = Record(["id":"c"])
        w.open(chat)
        Core.held = "/api/chats/c"
        let late = Task { await w.load("c") }
        await eventually { Core.count("GET /api/chats/c") == 1 }
        w.open(Record(["id":"other"]))
        w.open(chat)
        type("new draft", chat, in: w)
        Core.gate.signal()
        await late.value
        XCTAssertEqual(w.drafts["c"]?.text, "new draft")
        XCTAssertNil(w.error)
    }
}
