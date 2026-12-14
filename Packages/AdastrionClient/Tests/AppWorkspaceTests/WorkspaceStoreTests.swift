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

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        answers = ["GET /api/projects": (200, #"{"projects":[]}"#), "GET /api/models": (200, #"{"models":[]}"#),
                   "GET /api/code/status": (200, #"{"enabled":false}"#)]
        lose = 0; prompts = []; held = nil; gate = DispatchSemaphore(value: 0)
    }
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

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    nonisolated override func setUp() { Core.reset() }

    private func workspace(client: String = "phone") throws -> Workspace {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Core.self]
        return Workspace(api: CoreAPI(origin: try Origin("https://core.invalid"), configuration: config),
                         account: Record(["id": "me"]), controller: Controller(kind: "ios", id: client))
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
}
