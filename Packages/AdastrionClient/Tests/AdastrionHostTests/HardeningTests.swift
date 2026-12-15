// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import XCTest
@testable import AdastrionHost
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One check per finding of the host hardening review (numbers as in the review) that runs without a Mac, a Core or Pi:
/// Core is a URLProtocol stub and the channel's frames are captured. Nothing here installs Node or starts Pi.
final class HardeningTests: XCTestCase {
    var work: URL!
    var home: URL!
    let server = "http://127.0.0.1:9"

    override func setUpWithError() throws {
        let tmp = try XCTUnwrap(Folders.realPath(FileManager.default.temporaryDirectory.path))
        work = URL(fileURLWithPath: tmp).appendingPathComponent("host-hard-\(UUID().uuidString)")
        home = work.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("ADASTRION_HOST_HOME", home.path, 1)
        Stub.reset { _, _, _ in (404, ["error": "not_found"]) }
    }

    override func tearDown() {
        unsetenv("ADASTRION_HOST_HOME")
        try? FileManager.default.removeItem(at: work)
    }

    func testAtlasControlBoundaries() async throws {
        var f = folder(try dir("project"))
        f.atlasDelegation = false
        let chat = id()
        try saveMeta(Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1"))
        let (host, sent) = try await makeHost([f])
        host.queue.sync {
            func blocked(_ extra: Frame, _ reason: String) {
                host.handle(["type":"command","chatId":chat,"commandId":id(),"kind":"prompt","generation":0,
                             "payload":extra.merging(["message":"hello"]) { $1 }])
                XCTAssertEqual(sent.all.last?["code"] as? String, reason)
            }
            blocked(["reach":["postId":id()]], "bad_frame")
            blocked(["atlas":1], "bad_frame")
            blocked(["atlas":true,"recover":true], "forbidden")
            blocked(["atlas":true,"reach":["postId":id()]], "registration_disabled")
            host.handle(["type":"controller","chatId":chat,"controllerRevision":2,"controller":["kind":"atlas"]])
            host.handle(["type":"controller","chatId":chat,"controllerRevision":1,"controller":["kind":"app"]])
            blocked([:], "controller_held")
            host.handle(["type":"answer","chatId":chat,"questionId":id(),"atlas":true])
            XCTAssertEqual(sent.all.last?["code"] as? String,"forbidden")
            XCTAssertTrue(host.sessions[chat]!.meta.commands.isEmpty)
        }
    }

    func testHelperScopeAndTools() async throws {
        let f = folder(try dir("project")), lead = id(), child = id()
        try saveMeta(Session.Meta(chatId:lead, workspaceId:f.id, cwd:f.path, cwdId:f.canonicalId,server:server,deviceId:"dev-1"))
        Stub.reset(workspaces([["id":f.id,"appControl":true,"atlasDelegation":true]]))
        let (host,sent) = try await makeHost([f])
        func start(_ request:String, chat:String, parent:String, kind:String, workspace:String) {
            host.queue.sync {
                host.handle(["type":"rpc.req","id":request,"method":"session/start","chatId":chat,
                             "params":["workspaceId":workspace,"helper":["leadChatId":parent,"kind":kind]]])
            }
        }
        start("read",chat:child,parent:lead,kind:"look",workspace:f.id)
        await until("helper started") { sent.first { $0["id"] as? String == "read" } != nil }
        XCTAssertEqual(sent.first { $0["id"] as? String == "read" }?["ok"] as? Bool, true)
        XCTAssertEqual(host.queue.sync { host.sessions[child]?.meta.helper?.arguments },["--tools","read,grep,find,ls"])
        XCTAssertEqual(host.queue.sync { host.sessions[child]?.tree },lead)
        start("nested",chat:id(),parent:child,kind:"work",workspace:f.id)
        start("other",chat:id(),parent:lead,kind:"work",workspace:id())
        start("upgrade",chat:child,parent:lead,kind:"work",workspace:f.id)
        for key in ["nested","other","upgrade"] {
            XCTAssertEqual(sent.first { $0["id"] as? String == key }?["ok"] as? Bool, false)
        }
    }

    func testSessionSettingsValidationAndPersistence() async throws {
        let f = folder(try dir("project")), chat = id()
        try saveMeta(Session.Meta(chatId:chat,workspaceId:f.id,cwd:f.path,cwdId:f.canonicalId,server:server,deviceId:"dev-1"))
        let (host,sent) = try await makeHost([f])
        host.queue.sync {
            for (request, level) in [("valid","high"), ("bad","wild")] {
                host.handle(["type":"rpc.req","method":"session/settings","id":request,
                             "params":["chatId":chat,"model":"test/model","thinking":level,"ultra":true,"apiKey":"ignored"]])
            }
        }
        XCTAssertEqual(sent.first { $0["id"] as? String == "valid" }?["ok"] as? Bool,true)
        XCTAssertEqual(sent.first { $0["id"] as? String == "bad" }?["ok"] as? Bool,false)
        let (again,_) = try await makeHost([f])
        let cfg = try XCTUnwrap(again.queue.sync { again.sessions[chat]?.config })
        XCTAssertEqual(cfg["thinking"] as? String,"high")
        XCTAssertEqual(cfg["ultra"] as? Bool,true)
        XCTAssertNil(cfg["apiKey"])
    }

    func testUpdateHolds() async throws {
        let (host,_) = try await makeHost([])
        XCTAssertTrue(host.canUpdate)
        host.queue.sync { host.handle(["type":"update.hold","hold":true]) }
        host.reportUpdate("staged",version:"0.6",automatic:true)
        XCTAssertFalse(host.canUpdate)
        XCTAssertEqual(host.queue.sync { host.channel.update()["waiting"] as? String },"server_hold")
        host.queue.sync {
            host.handle(["type":"update.hold","hold":false])
            host.slots.holds["test"] = (.init("a","a","w","/test"),Date().addingTimeInterval(30))
        }
        XCTAssertFalse(host.canUpdate)
        XCTAssertEqual(host.queue.sync { host.updateReport["waiting"] as? String },"busy")
        host.queue.sync { host.slots.holds.removeAll() }
        XCTAssertTrue(host.canUpdate)
    }

    func testProjectPermissionConsent() async throws {
        let f = folder(try dir("project")), project = id()
        Stub.reset { method,_,body in
            if method == "PUT" {
                XCTAssertEqual(body["expectedRevision"] as? Int,3)
                XCTAssertEqual(body["policy"] as? String,"deny")
            }
            return (200,["projects":[["name":"Demo","projectId":project,"revision":3,"policy":method == "GET" ? "ask" : "deny"] as Frame]])
        }
        let (host,_) = try await makeHost([f])
        let list = try await host.projects(f)
        let row = try XCTUnwrap(list.first)
        XCTAssertEqual(row.policy,.ask)
        let (other,_) = try await makeHost([f])
        do { _ = try await other.setProject(row,policy:.allow); XCTFail("stale account") } catch { }
        try FileManager.default.moveItem(atPath:f.path,toPath:f.path + "-moved")
        _ = try dir("project")
        do { _ = try await host.setProject(row,policy:.allow); XCTFail("folder changed") } catch { }
        let changed = try await host.setProject(row,policy:.deny)
        XCTAssertEqual(changed.first?.policy,.deny)
        XCTAssertEqual(Stub.calls.filter { $0.0 == "PUT" }.count,1)
    }

    // MARK: helpers

    func dir(_ name: String) throws -> String {
        let d = work.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.path
    }

    func code(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch { return (error as? HostError)?.code ?? "\(error)" }
    }

    func folder(_ path: String, on: Bool = true) -> HostState.Folder {
        var f = HostState.Folder(id: UUID().uuidString.lowercased(), path: path, name: "f")
        f.appControl = on; f.atlasDelegation = on; f.canonicalId = Folders.identity(path)
        return f
    }

    func state(_ folders: [HostState.Folder], accepted: Bool = true) -> HostState {
        var s = HostState(server: server)
        s.deviceId = "dev-1"; s.refreshToken = "r"; s.accessToken = "a"; s.accessExpiresAt = .distantFuture
        s.confirmedAt = accepted ? Date() : nil
        s.folders = folders
        return s
    }

    func makeHost(_ folders: [HostState.Folder], persist: Bool = false) async throws -> (CodeHost, Sent) {
        let config = CoreLink.configuration()
        config.protocolClasses = [Stub.self]
        let link = try CoreLink(state: state(folders), session: URLSession(configuration: config), persist: persist)
        let host = try await CodeHost(link: link, version: "test")
        let sent = Sent()
        host.queue.sync { host.channel.tap = { sent.add($0) } }
        return (host, sent)
    }

    func saveMeta(_ meta: Session.Meta) throws {
        let d = home.appendingPathComponent("sessions/\(meta.chatId)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(meta).write(to: d.appendingPathComponent("meta.json"))
    }

    func until(_ what: String, seconds: Int = 5, _ check: @escaping () -> Bool) async {
        for _ in 0..<(seconds * 100) { if check() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("timed out waiting for \(what)")
    }

    func id() -> String { UUID().uuidString.lowercased() }

    func workspaces(_ list: [Frame]) -> (String, String, Frame) -> (Int, Frame) {
        { method, path, body in
            if method == "GET", path == "/api/code/device/workspaces" { return (200, ["workspaces": list]) }
            if method == "PATCH" { return (200, ["workspace": list.first { path.hasSuffix($0["id"] as! String) } ?? [:]]) }
            return (404, ["error": "not_found"])
        }
    }

    // MARK: findings

    /// #1: the host's state is written 0600 and is never listed, read or snapshotted, even from a folder containing it.
    func testHostStateStaysPrivate() throws {
        let file = home.appendingPathComponent("host.json")
        try HostPaths.write(Data("{}".utf8), to: file)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try "a\n".write(to: work.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let root = work.path
        XCTAssertEqual(Folders.deny(for: root, chatId: "c"), [home.path])
        for p in ["state", "state/host.json", "./state/host.json", "state/sessions/x"] {
            XCTAssertEqual(code { _ = try Folders.inside(root, p, deny: Folders.deny(for: root, chatId: "c")) }, "forbidden_path", p)
        }
        // only the session's own worktree is readable inside the host's folder
        XCTAssertEqual(Folders.deny(for: home.path + "/worktrees/c/pkg", chatId: "c"), [])
        XCTAssertEqual(Folders.deny(for: home.path + "/worktrees/other", chatId: "c"), [home.path])
        XCTAssertEqual(Folders.deny(for: home.path + "/sessions/c", chatId: "c"), [home.path])
        let (_, listing, _) = try CodeHost.answer("files/get", cwd: root, chatId: "c", start: nil, startedAt: Date(), held: false, params: ["path": ""])
        let names = ((try JSONSerialization.jsonObject(with: listing) as? Frame)?["entries"] as? [Frame])?.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["a.txt"])
        XCTAssertEqual(code { _ = try CodeHost.answer("files/get", cwd: root, chatId: "c", start: nil, startedAt: Date(), held: false, params: ["path": "state/host.json"]) }, "forbidden_path")
        guard Git.run(["init", "-q"], cwd: root).status == 0 else { throw XCTSkip("git is not installed") }
        let tree = try XCTUnwrap(Git.snapshot(root))
        XCTAssertEqual(Git.text(["ls-tree", "-r", "--name-only", tree], cwd: root), "a.txt")
    }

    /// #2: a folder replaced at its path, or reached through a link, is not the registered one; a file that is a link
    /// is never opened.
    func testReplacedFolderIsNotTheRegisteredOne() throws {
        let path = try dir("project")
        let id = try XCTUnwrap(Folders.identity(path))
        XCTAssertNil(code { try Folders.verify(path, id: id) })
        try FileManager.default.moveItem(atPath: path, toPath: path + "-old") // still there: the new one gets another inode
        _ = try dir("project")
        XCTAssertEqual(code { try Folders.verify(path, id: id) }, "workspace_unavailable")
        let link = work.appendingPathComponent("alias").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        XCTAssertEqual(code { try Folders.verify(link, id: Folders.identity(path)) }, "workspace_unavailable")
        try "secret".write(toFile: work.appendingPathComponent("outside.txt").path, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path + "/in.txt", withDestinationPath: work.appendingPathComponent("outside.txt").path)
        XCTAssertEqual(code { _ = try CodeHost.read(path + "/in.txt", again: { (path + "/in.txt", "in.txt", true) }) }, "forbidden_path")
    }

    /// #3: a worktree of a folder below its repository's top runs in that folder of the checkout, and a snapshot hashes
    /// only the folder's files.
    func testSubfolderKeepsItsScope() throws {
        let repo = try dir("repo")
        guard Git.run(["init", "-q"], cwd: repo).status == 0 else { throw XCTSkip("git is not installed") }
        let pkg = try dir("repo/pkg"), other = try dir("repo/other")
        try "a\n".write(toFile: pkg + "/a.txt", atomically: true, encoding: .utf8)
        try "b\n".write(toFile: other + "/b.txt", atomically: true, encoding: .utf8)
        _ = Git.run(["add", "-A"], cwd: repo)
        XCTAssertEqual(Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"], cwd: repo).status, 0)
        try "secret\n".write(toFile: other + "/secret.txt", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: pkg + "/new.txt", atomically: true, encoding: .utf8)
        let tree = try XCTUnwrap(Git.snapshot(pkg))
        let names = Git.text(["ls-tree", "-r", "--name-only", tree], cwd: repo)?.split(separator: "\n").map(String.init)
        XCTAssertEqual(names, ["other/b.txt", "pkg/a.txt", "pkg/new.txt"])
        let w = try Git.worktree(pkg, chatId: id(), base: nil)
        XCTAssertEqual(w.cwd, w.path + "/pkg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.cwd + "/a.txt"))
        XCTAssertNil(code { _ = try Folders.inside(w.cwd, "a.txt") })
        XCTAssertEqual(code { _ = try Folders.inside(w.cwd, "../other/b.txt") }, "forbidden_path")
        // a folder whose name starts and ends with a space is that folder in the checkout, not a neighbour
        let spaced = try dir("repo/ pkg ")
        try FileManager.default.createDirectory(atPath: repo + "/pkg ", withIntermediateDirectories: true)
        try "s\n".write(toFile: spaced + "/s.txt", atomically: true, encoding: .utf8)
        try "n\n".write(toFile: repo + "/pkg /n.txt", atomically: true, encoding: .utf8)
        _ = Git.run(["add", "-A"], cwd: repo)
        XCTAssertEqual(Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "y"], cwd: repo).status, 0)
        let s = try Git.worktree(spaced, chatId: id(), base: nil)
        XCTAssertEqual(s.cwd, s.path + "/ pkg ")
        XCTAssertTrue(FileManager.default.fileExists(atPath: s.cwd + "/s.txt"))
    }

    /// #4: Core's answer to a grant change never turns on here what this computer has off.
    func testStaleReplyNeverTurnsAGrantOn() async throws {
        var f = folder(try dir("project"))
        f.atlasDelegation = false
        Stub.reset(workspaces([["id": f.id, "appControl": true, "atlasDelegation": true]]))
        let (host, _) = try await makeHost([f])
        try await host.setGrants(f.id, appControl: true)
        let now = await host.link.state.folders.first
        XCTAssertEqual(now?.appControl, true)
        XCTAssertEqual(now?.atlasDelegation, false)
    }

    /// #5: file views follow Core's registrations: off at Core is off here, a folder Core forgot is dropped, a grant off
    /// here is turned off at Core, and the view is refused.
    func testFileViewsFollowCoresGrants() async throws {
        let f = folder(try dir("project")), gone = folder(try dir("gone"))
        var local = f
        local.atlasDelegation = false
        let chat = id()
        try saveMeta(Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1"))
        Stub.reset(workspaces([["id": f.id, "appControl": false, "atlasDelegation": true]]))
        let (host, sent) = try await makeHost([local, gone])
        host.queue.sync { host.handle(["type": "rpc.req", "id": "v1", "method": "files/get", "chatId": chat, "params": ["path": ""]]) }
        await until("the file answer") { sent.first { $0["id"] as? String == "v1" } != nil }
        let res = try XCTUnwrap(sent.first { $0["id"] as? String == "v1" })
        XCTAssertEqual(res["ok"] as? Bool, false)
        XCTAssertEqual((res["error"] as? Frame)?["code"] as? String, "registration_disabled")
        let folders = await host.link.state.folders
        XCTAssertEqual(folders.map(\.id), [f.id])
        XCTAssertEqual(folders.first?.appControl, false)
        XCTAssertTrue(Stub.calls.contains { $0.0 == "PATCH" && $0.2["atlasDelegation"] as? Bool == false })
    }

    /// #6: the grants and the session's folder are checked when a prompt is admitted (and again when it would reach
    /// Pi); M8: a prompt that ended without Pi ends the same way when sent again, with a code Core does not retry.
    func testPromptsAreCheckedAndFailuresReplayed() async throws {
        let f = folder(try dir("project"))
        let sub = try dir("project/sub")
        let moved = id(), chat = id(), prompt = id(), failed = id()
        // the session's own folder is not the one it started in any more
        try saveMeta(Session.Meta(chatId: moved, workspaceId: f.id, cwd: sub, cwdId: "0:0", server: server, deviceId: "dev-1"))
        var meta = Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1")
        meta.commands = [.init(id: failed, outcome: "failed", code: "workspace_unavailable")]
        try saveMeta(meta)
        let (host, sent) = try await makeHost([f])
        host.queue.sync { host.handle(["type": "command", "chatId": moved, "commandId": prompt, "kind": "prompt", "generation": 0, "payload": ["message": "hi"]]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "workspace_unavailable")
        XCTAssertEqual(sent.all.last?["ref"] as? String, prompt)
        XCTAssertEqual(host.queue.sync { host.sessions[moved]!.meta.commands.count }, 0)
        XCTAssertFalse(sent.all.contains { $0["type"] as? String == "receipt" })
        // the failed one is listed as done with, and sent again gets a failure Core does not retry
        let listed = host.queue.sync { host.sessions[chat]!.hello["commands"] as? [Frame] }
        XCTAssertEqual(listed?.first?["givenToPi"] as? Bool, true)
        host.queue.sync {
            host.sessions[chat]!.resume(cursor: (0, 0), replica: .init())
            host.handle(["type": "command", "chatId": chat, "commandId": failed, "kind": "prompt", "generation": 0, "payload": ["message": "hi"]])
        }
        XCTAssertEqual(sent.all.last { $0["type"] as? String == "receipt" }?["givenToPi"] as? Bool, true)
        let event = sent.all.last { $0["type"] as? String == "session.event" }?["event"] as? Frame
        XCTAssertEqual(event?["type"] as? String, "prompt_failed")
        XCTAssertEqual(event?["code"] as? String, "prompt_refused")
        // App control off here: the next prompt is refused outright
        host.queue.sync { host.folders[0].appControl = false }
        host.queue.sync { host.handle(["type": "command", "chatId": chat, "commandId": id(), "kind": "prompt", "generation": 0, "payload": ["message": "hi"]]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "registration_disabled")
    }

    /// H1: an Off counts here at once, before it is saved or Core hears of it, and stays off when the save fails;
    /// the folder shows the failure instead of turning back on.
    func testLocalOffSurvivesAFailedSave() async throws {
        let f = folder(try dir("project"))
        let (host, sent) = try await makeHost([f], persist: true)
        // host.json cannot be replaced: every save fails
        try FileManager.default.createDirectory(at: home.appendingPathComponent("host.json/blocked"), withIntermediateDirectories: true)
        let seen = Sent()
        Stub.reset { method, path, body in
            if method == "PATCH" { seen.add(["offHere": host.queue.sync { host.folders.first?.appControl == false }]) }
            if method == "DELETE" { return (503, ["error": "unavailable"]) }
            return self.workspaces([["id": f.id, "appControl": true, "atlasDelegation": true]])(method, path, body)
        }
        do { try await host.setGrants(f.id, appControl: false); XCTFail("a failed save was not reported") }
        catch { XCTAssertEqual((error as? HostError)?.code, "sync_failed") }
        let unsaved = await host.flush()
        XCTAssertNotNil(unsaved) // what Quit shows before the app goes
        XCTAssertEqual(seen.all.first?["offHere"] as? Bool, true) // off before Core was asked
        XCTAssertTrue(Stub.calls.contains { $0.0 == "PATCH" && $0.2["appControl"] as? Bool == false }) // and Core told anyway
        let now = host.status.folders.first
        XCTAssertEqual(now?.folder.appControl, false)
        XCTAssertNotNil(now?.syncError)
        XCTAssertEqual(host.queue.sync { host.allowed(f.id) }?.code, "registration_disabled")
        // Core still has it on and the disk still fails: a sync keeps it off and tells Core again
        try? await host.sync()
        XCTAssertEqual(host.status.folders.first?.folder.appControl, false)
        XCTAssertEqual(Stub.calls.filter { $0.0 == "PATCH" && $0.2["appControl"] as? Bool == false }.count, 2)
        // a forget Core does not take: its work stays off and the folder stays listed with the error
        do { try await host.forget(f.id); XCTFail("a failed forget was not reported") } catch { XCTAssertEqual((error as? HostError)?.code, "sync_failed") }
        XCTAssertEqual(host.status.folders.map { $0.folder.atlasDelegation }, [false])
        XCTAssertTrue(host.status.folders.first?.syncError?.contains("Not forgotten") == true)
        _ = sent
    }

    /// host.json as saved (the secrets aside, which macOS keeps in the Keychain).
    func saved() -> HostState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? Data(contentsOf: home.appendingPathComponent("host.json"))).flatMap { try? decoder.decode(HostState.self, from: $0) }
    }

    /// New 1: an Off is saved at once, never behind a folder change still waiting on Core, and flush (what Quit awaits)
    /// waits for that save.
    func testOffIsSavedBeforeCoreAnswers() async throws {
        let f = folder(try dir("project")), other = try dir("other")
        let (host, _) = try await makeHost([f], persist: true)
        Stub.reset { method, path, body in
            if method == "POST" { Thread.sleep(forTimeInterval: 1.5); return (200, ["workspace": ["id": "w-other", "name": "other"]]) }
            return self.workspaces([["id": f.id, "appControl": true, "atlasDelegation": true]])(method, path, body)
        }
        let add = Task { try await host.addFolder(URL(fileURLWithPath: other)) }
        await until("the registration at Core") { Stub.calls.contains { $0.0 == "POST" } }
        let off = Task { try await host.setGrants(f.id, appControl: false) }
        await until("the Off on disk") { self.saved()?.denied?[f.id]?.app != nil }
        let flushed = await host.flush()
        XCTAssertNil(flushed)
        XCTAssertFalse(Stub.calls.contains { $0.0 == "PATCH" }) // saved before Core was even asked
        XCTAssertEqual(host.status.folders.first { $0.id == f.id }?.folder.appControl, false)
        _ = try await add.value
        try await off.value
        XCTAssertNotNil(saved()?.denied?[f.id]?.app)
    }

    /// New 2 and New 9: a Forget made while an earlier enable waits for Core counts at once and is not undone by that
    /// enable's answer; until Core removes the folder it stays off, and every sync asks Core again.
    func testOlderEnableNeverUndoesForget() async throws {
        var f = folder(try dir("project"))
        f.atlasDelegation = false
        let deletes = Sent()
        Stub.reset { method, path, body in
            if method == "PATCH" { Thread.sleep(forTimeInterval: 1); return (200, ["workspace": ["id": f.id, "appControl": true, "atlasDelegation": true]]) }
            if method == "DELETE" { deletes.add([:]); return deletes.all.count == 1 ? (503, ["error": "unavailable"]) : (200, [:]) }
            if method == "GET" { return (200, ["workspaces": deletes.all.count < 2 ? [["id": f.id, "appControl": true, "atlasDelegation": true]] : []]) }
            return (404, ["error": "not_found"])
        }
        let (host, _) = try await makeHost([f])
        XCTAssertNil(host.queue.sync { host.allowed(f.id) })
        let enable = Task { try await host.setGrants(f.id, atlasDelegation: true) }
        await until("the enable at Core") { Stub.calls.contains { $0.0 == "PATCH" } }
        let forget = Task { try await host.forget(f.id) }
        await until("the Forget counting") { host.queue.sync { host.allowed(f.id) } != nil }
        try await enable.value
        XCTAssertEqual(host.queue.sync { host.allowed(f.id) }?.code, "registration_disabled")
        XCTAssertEqual(host.status.folders.first?.folder.atlasDelegation, false)
        do { try await forget.value; XCTFail("a failed DELETE was not reported") } catch { XCTAssertEqual((error as? HostError)?.code, "sync_failed") }
        let pending = await host.link.state.denied?[f.id]?.forget
        XCTAssertNotNil(pending)
        XCTAssertEqual(host.status.folders.first?.folder.appControl, false)
        XCTAssertTrue(host.status.folders.first?.syncError?.contains("Not forgotten") == true)
        // the next sync removes it again, and only then is it gone here
        try await host.sync()
        XCTAssertEqual(deletes.all.count, 2)
        XCTAssertEqual(host.status.folders.count, 0)
        let left = await host.link.state.denied?[f.id]
        XCTAssertNil(left)
    }

    /// New 5: a grant Core turned on counts here only once it is saved.
    func testEnableCountsOnlyOnceSaved() async throws {
        var f = folder(try dir("project"))
        f.appControl = false
        let (host, _) = try await makeHost([f], persist: true)
        Stub.reset(workspaces([["id": f.id, "appControl": true, "atlasDelegation": true]]))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("host.json/blocked"), withIntermediateDirectories: true)
        do { try await host.setGrants(f.id, appControl: true); XCTFail("a failed save was not reported") } catch {}
        XCTAssertTrue(Stub.calls.contains { $0.0 == "PATCH" && $0.2["appControl"] as? Bool == true })
        let kept = await host.link.state.folders.first?.appControl
        XCTAssertEqual(kept, false)
        XCTAssertEqual(host.status.folders.first?.folder.appControl, false)
        XCTAssertEqual(host.queue.sync { host.allowed(f.id) }?.code, "registration_disabled")
    }

    /// New 3: a look that cannot read every process still kills what it found and never counts as empty; a session
    /// whose last tree was left so carries that through an idle Stop and shutdown instead of reporting them clean.
    func testIncompleteSweepIsCarriedOver() async throws {
        let marker = id()
        let sleeper = { (env: [String: String]) throws -> Process in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sleep")
            p.arguments = ["30"]
            p.environment = env
            try p.run()
            return p
        }
        let other = id()
        let marked = try sleeper([Sweep.variable: marker]), older = try sleeper([Sweep.variable: other]), hidden = try sleeper([:])
        defer { hidden.terminate() }
        await until("the marked process") { !Sweep.marked(marker).pids.isEmpty }
        let unreadable = hidden.processIdentifier
        Sweep.inspect = { pid, buffer in pid == unreadable ? .unreadable : Sweep.environment(pid, &buffer) }
        defer { Sweep.inspect = { Sweep.environment($0, &$1) } }
        let look = Sweep.marked(marker)
        XCTAssertFalse(look.complete)
        XCTAssertEqual(look.pids, [marked.processIdentifier]) // found, although the look is incomplete
        let f = folder(try dir("project")), chat = id()
        try saveMeta(Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1"))
        let (host, sent) = try await makeHost([f])
        // two earlier engines left unresolved: each is looked at again
        host.queue.sync { host.sessions[chat]!.unresolved = [marker, other] }
        host.queue.sync { host.handle(["type": "stop", "chatId": chat, "generation": 0, "requestKey": "k1"]) }
        await until("the stop's answer", seconds: 15) { sent.first { $0["type"] as? String == "stop.ack" } != nil }
        XCTAssertEqual(sent.first { $0["type"] as? String == "stop.ack" }?["confirmed"] as? Bool, false)
        marked.waitUntilExit(); older.waitUntilExit()
        XCTAssertEqual([marked.terminationReason, older.terminationReason], [.uncaughtSignal, .uncaughtSignal]) // the matches it found were killed
        XCTAssertEqual(host.queue.sync { host.sessions[chat]!.unresolved }, [marker, other])
        let clean = await host.shutdown()
        XCTAssertFalse(clean)
    }

    /// verify3 #1: a line still queued for Pi when its folder's access ends never reaches Pi (its call is answered
    /// here), and one Pi stopped reading in the middle of is reported, so that Pi is ended.
    func testRevokedInputNeverReachesPi() throws {
        signal(SIGPIPE, SIG_IGN)
        let pipe = Pipe()
        let input = PiInput(pipe.fileHandleForWriting)
        let big = Data(repeating: 0x61, count: 1 << 20) + Data([0x0a]) // more than a pipe holds: Pi stops reading in it
        input.write(big)
        let dropped = expectation(description: "the queued prompt dropped")
        input.write(Data("{\"type\":\"prompt\"}\n".utf8)) { dropped.fulfill() }
        var ready = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&ready, 1, 5000), 1) // the big line is being written
        XCTAssertTrue(input.drop())
        // Pi reads again: it gets the rest of that line and nothing after it
        var got = 0
        while got < big.count { let d = pipe.fileHandleForReading.readData(ofLength: big.count - got); if d.isEmpty { break }; got += d.count }
        XCTAssertEqual(got, big.count)
        wait(for: [dropped], timeout: 5)
        XCTAssertEqual(poll(&ready, 1, 200), 0)
        XCTAssertFalse(input.drop()) // nothing is being written now
    }

    /// H7: one process per host folder; a second one refuses to write and says why.
    func testHomeIsLockedToOneProcess() throws {
        let other = work.appendingPathComponent("other-home")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let fd = open(other.appendingPathComponent("host.lock").path, O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(code { try HomeLock.acquire(other) }, "host_busy")
        close(fd)
        XCTAssertNil(code { try HomeLock.acquire(other) })
        XCTAssertNil(code { try HomeLock.acquire(other) })
    }

    /// H2: a sign-in nobody accepted here is kept apart and never replaces the accepted one until it is accepted.
    func testUnacceptedSignInIsStagedApart() async throws {
        #if os(macOS)
        throw XCTSkip("macOS keeps the secrets in the login Keychain")
        #else
        var accepted = state([])
        accepted.deviceName = "old"
        try HostPaths.save(accepted)
        var fresh = HostState(server: server)
        fresh.deviceId = "dev-2"; fresh.refreshToken = "r2"
        let link = try CoreLink(state: fresh)
        try await link.update { $0.deviceName = "new" }
        XCTAssertEqual(HostPaths.load()?.deviceName, "old")
        XCTAssertEqual(HostPaths.loadPending()?.deviceId, "dev-2")
        try await link.confirm(name: nil)
        XCTAssertEqual(HostPaths.load()?.deviceId, "dev-2")
        XCTAssertNotNil(HostPaths.load()?.confirmedAt)
        XCTAssertNil(HostPaths.loadPending())
        #endif
    }

    /// M11: a session file this version cannot read (newer, damaged) is set aside, never dropped or given to this
    /// sign-in; a start for a chat whose folder is another sign-in's sets that aside too. H6: a host shut down starts
    /// nothing.
    func testUnreadableSessionsAreSetAside() async throws {
        let f = folder(try dir("project"))
        let newer = id(), broken = id(), first = id(), elsewhere = id()
        var m = Session.Meta(chatId: newer, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1")
        m.format = 2
        try saveMeta(m)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("sessions/\(broken)"), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: home.appendingPathComponent("sessions/\(broken)/meta.json"))
        var old = Session.Meta(chatId: first, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1")
        old.format = nil
        try saveMeta(old)
        try saveMeta(Session.Meta(chatId: elsewhere, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: "https://other.example", deviceId: "dev-9"))
        Stub.reset(workspaces([["id": f.id, "appControl": true, "atlasDelegation": true]]))
        let (host, sent) = try await makeHost([f])
        XCTAssertEqual(host.queue.sync { Array(host.sessions.keys) }, [first])
        let aside = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("quarantine").path)
        XCTAssertEqual(Set(aside.map { String($0.prefix(36)) }), [newer, broken])
        XCTAssertTrue(host.status.lastError?.contains("set aside") == true)
        host.queue.sync { host.handle(["type": "rpc.req", "id": "s1", "method": "session/start", "chatId": elsewhere, "params": ["workspaceId": f.id, "mode": "direct"]]) }
        await until("the start") { sent.first { $0["id"] as? String == "s1" } != nil }
        XCTAssertEqual(sent.first { $0["id"] as? String == "s1" }?["ok"] as? Bool, true)
        XCTAssertEqual(host.queue.sync { host.sessions[elsewhere]?.meta.server }, server)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("quarantine").path).count, 3)
        // a folder inside the host's own state is never registered
        do { _ = try await host.addFolder(home.appendingPathComponent("sessions")); XCTFail("registered host state") }
        catch { XCTAssertEqual((error as? HostError)?.code, "forbidden_path") }
        let clean = await host.shutdown()
        XCTAssertTrue(clean)
        XCTAssertEqual(host.queue.sync { host.allowed(f.id) }?.code, "device_offline")
        host.queue.sync { host.handle(["type": "rpc.req", "id": "s2", "method": "session/start", "chatId": id(), "params": ["workspaceId": f.id, "mode": "direct"]]) }
        await until("the refused start") { sent.first { $0["id"] as? String == "s2" } != nil }
        XCTAssertEqual((sent.first { $0["id"] as? String == "s2" }?["error"] as? Frame)?["code"] as? String, "device_offline")
    }

    /// #7: a sweep kills what carries the session's marker, whatever it is called, and says when nothing is left; a
    /// stop for a session this computer does not have is refused.
    func testSweepEndsMarkedProcesses() async throws {
        let marker = id()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        p.environment = [Sweep.variable: marker]
        try p.run()
        await until("the marked process") { !Sweep.marked(marker).pids.isEmpty }
        // markers match whole: another engine's that starts the same is not this one's
        XCTAssertEqual(Sweep.marked(String(marker.dropLast())).pids, [])
        let r = Sweep.sweep(marker)
        XCTAssertTrue(r.empty)
        XCTAssertEqual(r.killed, 1)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .uncaughtSignal)
        let (host, sent) = try await makeHost([])
        host.queue.sync { host.handle(["type": "stop", "chatId": id(), "generation": 0, "requestKey": "k1"]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "unknown_session")
        XCTAssertEqual(sent.all.last?["ref"] as? String, "k1")
    }

    /// #8 and #10: a restarted host lists the prompts it admitted as possibly given to Pi, never gives one again, and
    /// resumes only its own sign-in's sessions. #13: a chunked command starts over at chunk 0.
    func testRestartNeverRunsAPromptTwice() async throws {
        let f = folder(try dir("project"))
        let chat = id(), other = id(), given = id(), admitted = id(), done = id()
        var meta = Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1")
        meta.generation = 1
        meta.commands = [.init(id: given, givenToPi: true, generation: 1), .init(id: admitted), .init(id: done, givenToPi: true, outcome: "delivered", generation: 1)]
        try saveMeta(meta)
        try saveMeta(Session.Meta(chatId: other, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: "https://other.example", deviceId: "dev-1"))
        let (host, sent) = try await makeHost([f])
        XCTAssertEqual(host.queue.sync { Array(host.sessions.keys) }, [chat])
        let hello = host.queue.sync { host.sessions[chat]!.hello }
        let commands = try XCTUnwrap(hello["commands"] as? [Frame])
        XCTAssertEqual(commands.map { $0["givenToPi"] as? Bool }, [true, true, true])
        XCTAssertEqual(commands.map { $0["generation"] as? Int }, [nil, nil, 1])
        // Core sends the one it has no receipt for again, in two chunks after a restarted first one
        let body = try JSONSerialization.data(withJSONObject: ["message": "hi"])
        let head: Frame = ["type": "command", "chatId": chat, "commandId": admitted, "kind": "prompt", "generation": 1]
        let chunk = { (i: Int, last: Bool, d: Data) in head.merging(["index": i, "last": last, "data": d.base64EncodedString()]) { $1 } }
        host.queue.sync {
            host.handle(chunk(0, false, Data("garbage".utf8)))
            host.handle(chunk(0, false, body.prefix(5)))
            host.handle(chunk(1, true, body.dropFirst(5)))
        }
        let receipt = try XCTUnwrap(sent.all.last { $0["type"] as? String == "receipt" })
        XCTAssertEqual(receipt["commandId"] as? String, admitted)
        XCTAssertEqual(receipt["givenToPi"] as? Bool, true)
        let after = host.queue.sync { host.sessions[chat]!.hello }
        XCTAssertEqual(after["queue"] as? [String], [])
        XCTAssertEqual(host.queue.sync { host.sessions[chat]!.meta.commands.first { $0.id == admitted }?.outcome }, "failed")
        // chunks that disagree on the generation are refused
        host.queue.sync {
            host.handle(chunk(0, false, body.prefix(5)).merging(["commandId": given]) { $1 })
            host.handle(chunk(1, true, body.dropFirst(5)).merging(["commandId": given, "generation": 2]) { $1 })
        }
        XCTAssertEqual(sent.all.last?["code"] as? String, "bad_frame")
    }

    /// #9: a cached extension is checked again on every launch: a changed file, a link or a malformed name is refused.
    func testExtensionCacheIsRechecked() throws {
        let files = [("index.ts", "export default 1\n")]
        let entries = files.map { ["path": $0.0, "sha256": sha256Hex(Data($0.1.utf8)), "content": $0.1] }
        let bundle = sha256Hex(Data(entries.map { "\($0["path"]!) \($0["sha256"]!)\n" }.sorted().joined().utf8))
        let index = try PiExtension.install(["sha256": bundle, "files": entries], home: home)
        let cache = index.deletingLastPathComponent()
        XCTAssertNotNil(PiExtension.cached(cache, bundle: bundle))
        try "export default 2\n".write(to: index, atomically: true, encoding: .utf8)
        XCTAssertNil(PiExtension.cached(cache, bundle: bundle))
        // installing again replaces the changed copy
        XCTAssertEqual(try String(contentsOf: try PiExtension.install(["sha256": bundle, "files": entries], home: home), encoding: .utf8), "export default 1\n")
        let moved = work.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: cache, to: moved)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: moved)
        XCTAssertNil(PiExtension.cached(cache, bundle: bundle))
        XCTAssertThrowsError(try PiExtension.install(["sha256": "../" + bundle.dropFirst(3), "files": entries], home: home))
        // M9: starts publishing the same bundle at once all get one checked copy
        try FileManager.default.removeItem(at: cache)
        let results = Sent()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            results.add(["ok": (try? PiExtension.install(["sha256": bundle, "files": entries], home: home)).map { PiExtension.cached($0.deletingLastPathComponent(), bundle: bundle) != nil } ?? false])
        }
        XCTAssertEqual(results.all.map { $0["ok"] as? Bool }, Array(repeating: true, count: 8))
    }

    /// #11: frames for another generation or an older controller never reach the current run; Atlas never answers a
    /// session that was not started for it.
    func testStaleFramesAreRefused() async throws {
        let f = folder(try dir("project"))
        let chat = id()
        var meta = Session.Meta(chatId: chat, workspaceId: f.id, cwd: f.path, cwdId: f.canonicalId, server: server, deviceId: "dev-1")
        meta.generation = 2
        try saveMeta(meta)
        let (host, sent) = try await makeHost([f])
        host.queue.sync { host.handle(["type": "stop", "chatId": chat, "generation": 1, "requestKey": "old"]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "stale_generation")
        host.queue.sync { host.handle(["type": "command", "chatId": chat, "commandId": id(), "kind": "prompt", "generation": 1, "payload": ["message": "x"]]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "stale_generation")
        host.queue.sync {
            host.handle(["type": "controller", "chatId": chat, "controllerRevision": 5])
            host.handle(["type": "controller", "chatId": chat, "controllerRevision": 4])
        }
        XCTAssertEqual(host.queue.sync { host.sessions[chat]!.controller?["controllerRevision"] as? Int }, 5)
        // settings for another engine are not this one's
        host.queue.sync { host.handle(["type": "reconfigure", "chatId": chat, "generation": 1, "config": ["model": "Other"]]) }
        XCTAssertNil(host.queue.sync { host.sessions[chat]!.meta.config })
        host.queue.sync { host.handle(["type": "reconfigure", "chatId": chat, "generation": 2, "config": ["model": "Other"]]) }
        XCTAssertNotNil(host.queue.sync { host.sessions[chat]!.meta.config })
        host.queue.sync { host.handle(["type": "answer", "chatId": chat, "questionId": "q", "requestKey": "a1", "atlas": true, "response": ["confirmed": true]]) }
        XCTAssertEqual(sent.all.last?["code"] as? String, "forbidden")
        host.queue.sync { host.handle(["type": "answer", "chatId": chat, "questionId": "q", "requestKey": "a2", "response": ["confirmed": true]]) }
        XCTAssertEqual(sent.all.last?["status"] as? String, "invalid")
    }

    /// #12: a start sent again for the same chat and target gets the same session; another target is refused.
    func testStartsCoalesce() async throws {
        let f = folder(try dir("project")), g = folder(try dir("second"))
        Stub.reset(workspaces([["id": f.id, "appControl": true, "atlasDelegation": true], ["id": g.id, "appControl": true, "atlasDelegation": true]]))
        let (host, sent) = try await makeHost([f, g])
        let chat = id()
        let start = { (rpc: String, ws: String) -> Frame in ["type": "rpc.req", "id": rpc, "method": "session/start", "chatId": chat, "params": ["workspaceId": ws, "mode": "direct"]] }
        host.queue.sync {
            host.handle(start("s1", f.id))
            host.handle(start("s2", f.id))
            host.handle(start("s3", g.id))
        }
        await until("both answers") { sent.first { $0["id"] as? String == "s1" } != nil && sent.first { $0["id"] as? String == "s2" } != nil }
        let r = ["s1", "s2", "s3"].map { rpc in sent.first { $0["id"] as? String == rpc } }
        XCTAssertEqual(r.map { $0?["ok"] as? Bool }, [true, true, false])
        XCTAssertEqual(((r[2]?["error"] as? Frame)?["code"]) as? String, "session_exists")
        let session = { (i: Int) in ((r[i]?["result"] as? Frame)?["session"] as? Frame)?["cwd"] as? String }
        XCTAssertEqual(session(0), f.path)
        XCTAssertEqual(session(1), f.path)
        XCTAssertEqual(host.queue.sync { host.sessions.count }, 1)
        host.queue.sync { host.handle(start("s4", g.id)) }
        XCTAssertEqual(((sent.first { $0["id"] as? String == "s4" }?["error"] as? Frame)?["code"]) as? String, "session_exists")
    }

    /// #13: sessions past what one hello holds go in pages of at most 256.
    func testHelloIsPaged() {
        let sessions: [Frame] = (0..<300).map { ["chatId": "\($0)"] }
        XCTAssertEqual(Channel.pages(sessions, first: Wire.maxFrameBytes).map(\.count), [256, 44])
        XCTAssertEqual(Channel.pages(sessions, first: 0).map(\.count), [0, 256, 44])
    }

    /// #14: an install moves into place whole; one already complete is kept, one missing its entry point is replaced.
    func testRuntimeInstallsAreWhole() throws {
        let final = work.appendingPathComponent("node"), entry = final.appendingPathComponent("bin/node")
        func stage(_ text: String) throws -> URL {
            let s = work.appendingPathComponent(".stage-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: s.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try text.write(to: s.appendingPathComponent("bin/node"), atomically: true, encoding: .utf8)
            return s
        }
        try FileManager.default.createDirectory(at: final, withIntermediateDirectories: true) // an interrupted install
        try "partial".write(to: final.appendingPathComponent("partial"), atomically: true, encoding: .utf8)
        try PiRuntime.publish(try stage("one"), as: final, entry: entry)
        XCTAssertEqual(try String(contentsOf: entry, encoding: .utf8), "one")
        try PiRuntime.publish(try stage("two"), as: final, entry: entry)
        XCTAssertEqual(try String(contentsOf: entry, encoding: .utf8), "one")
    }

    /// #15: device calls keep no cookies, credentials or cache, and never follow a redirect.
    func testDeviceCallsCarryNoCookiesOrRedirects() {
        let c = CoreLink.configuration()
        XCTAssertNil(c.httpCookieStorage)
        XCTAssertFalse(c.httpShouldSetCookies)
        XCTAssertNil(c.urlCredentialStorage)
        XCTAssertNil(c.urlCache)
        let url = URL(string: "https://example.com/a")!
        var followed: URLRequest?? = .none
        NoRedirect().urlSession(URLSession.shared, task: URLSession.shared.dataTask(with: url),
                                willPerformHTTPRedirection: HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!,
                                newRequest: URLRequest(url: URL(string: "https://elsewhere.example/a")!)) { followed = .some($0) }
        XCTAssertEqual(followed, .some(nil))
    }

    /// #16: a sign-in the person here did not accept cannot host.
    func testUnacceptedSignInCannotHost() async throws {
        let link = try CoreLink(state: state([], accepted: false), persist: false)
        do { _ = try await CodeHost(link: link, version: "test"); XCTFail("hosted without acceptance") }
        catch { XCTAssertEqual((error as? HostError)?.code, "not_accepted") }
    }
}

/// Frames the host sent, in order.
final class Sent {
    private let lock = NSLock()
    private var frames: [Frame] = []
    func add(_ f: Frame) { lock.lock(); frames.append(f); lock.unlock() }
    var all: [Frame] { lock.lock(); defer { lock.unlock() }; return frames }
    func first(where match: (Frame) -> Bool) -> Frame? { all.first(where: match) }
}

/// Core as a stub: every request of the test's URLSession is answered by `handler` and recorded.
final class Stub: URLProtocol {
    private static let lock = NSLock()
    private static var handler: (String, String, Frame) -> (Int, Frame) = { _, _, _ in (404, [:]) }
    private static var recorded: [(String, String, Frame)] = []
    static var calls: [(String, String, Frame)] { lock.lock(); defer { lock.unlock() }; return recorded }
    static func reset(_ h: @escaping (String, String, Frame) -> (Int, Frame)) { lock.lock(); handler = h; recorded = []; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            stream.open()
            while true { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close()
            body = data
        }
        let frame = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? Frame } ?? [:]
        let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
        Stub.lock.lock()
        Stub.recorded.append((method, path, frame))
        let h = Stub.handler
        Stub.lock.unlock()
        let (status, json) = h(method, path, frame)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
