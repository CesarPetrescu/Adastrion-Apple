// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

/// Core's events route: at most two per page here (200 on Core), `lastSeq` the task's newest.
private final class EventPages: URLProtocol {
    static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let after = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "after" }?.value ?? ""
        Self.asked.append(after)
        let seqs = [3, 7, 9, 12, 20].filter { $0 > Int(after) ?? 0 }.prefix(2)
        let body = #"{"lastSeq":20,"events":["# + seqs.map { #"{"seq":\#($0),"kind":"message"}"# }.joined(separator: ",") + "]}"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class DecisionTests: XCTestCase {
    private let digest = String(repeating: "c", count: 64)
    private func events(reasons: [String], projects: [[String: Any]] = []) throws -> [Record] {
        let json = """
        {"events":[{"seq":1,"kind":"consent","refs":[{"digest":"\(String(repeating: "b", count: 64))","package":{}}]},
          {"seq":2,"kind":"consent","refs":[{"digest":"\(digest)","reasons":\(reasons),"package":{"objective":"Draft the plan",
          "acceptance":["One page"],"sources":[{"title":"Notes","status":"current","excerpt":"Hello"}]}}]}]}
        """.replacingOccurrences(of: "[\"", with: "[\"")
        var list = try Record(data: Data(json.utf8)).records("events")
        if !projects.isEmpty {
            var ref = (list[1].fields["refs"] as! [[String: Any]])[0]
            var package = ref["package"] as! [String: Any]
            package["projectPermissions"] = projects
            ref["package"] = package
            list[1] = list[1].merging(["refs": [ref]])
        }
        return list
    }

    func testNewestPackageAndShareChoices() throws {
        let package = try XCTUnwrap(ConsentPackage(events: try events(reasons: ["personal"])))
        XCTAssertEqual([package.digest, package.objective, package.sources.first?.text("excerpt")], [digest, "Draft the plan", "Hello"])
        let task = Record(["id": UUID().uuidString, "state": "waiting", "reason": "consent", "destination": "coordinator", "projectId": UUID().uuidString])
        let allow = try Decision.allow.change(for: task, package: package, key: "k")
        XCTAssertEqual([allow.path, allow.body?["decision"] as? String, allow.body?["digest"] as? String], ["/api/agent-tasks/\(task.id)/consent", "approve", digest])
        XCTAssertEqual(try Decision.decline.change(for: task, package: package, key: "k").body?["decision"] as? String, "decline")
        let always = try Decision.alwaysProject(revision: 4).change(for: task, package: package, key: "k")
        XCTAssertEqual((always.body?["rememberPersonal"] as? [String: Any])?["confirmed"] as? Bool, true)
        XCTAssertThrowsError(try Decision.allowProjects.change(for: task, package: package, key: "k"))
        XCTAssertThrowsError(try Decision.allow.change(for: task.merging(["state": "running"]), package: package, key: "k"))
    }

    func testComputerTaskRemembersPendingProjects() throws {
        let asked = UUID().uuidString
        let package = try XCTUnwrap(ConsentPackage(events: try events(reasons: [], projects: [
            ["projectId": asked, "name": "Launch", "policy": "ask", "revision": 2],
            ["projectId": UUID().uuidString, "name": "Other", "policy": "allow", "revision": 1]])))
        let task = Record(["id": UUID().uuidString, "state": "waiting", "reason": "consent", "destination": "device_code"])
        XCTAssertFalse(Decision.alwaysProject(revision: 0).offered(for: task, package: package))
        let remember = try Decision.allowProjects.change(for: task, package: package, key: "k").body?["rememberProjects"] as? [[String: Any]]
        XCTAssertEqual(remember?.count, 1)
        XCTAssertEqual(remember?.first?["projectId"] as? String, asked)
        XCTAssertEqual(remember?.first?["expectedRevision"] as? Int, 2)
    }

    func testFailuresAndPreparation() {
        for state in ["failed", "recovery"] {
            XCTAssertTrue(Record(["kind":"command","state":state,"aged":true]).isMessageFailure)
        }
        XCTAssertFalse(Record(["kind":"task","state":"failed"]).isMessageFailure)
        XCTAssertFalse(Record(["kind":"command","state":"running"]).isMessageFailure)
        let agent = Record(["id":UUID().uuidString,"mode":"agent"])
        XCTAssertTrue(agent.mayPrepareAgent)
        for override in [["mode":"chat"], ["temporary":true], ["agentTaskId":"task"], ["chromeStorage":"shared"],
                         ["execution":["kind":"device"]], ["parentChatId":"parent"]] as [[String:Any]] {
            XCTAssertFalse(agent.merging(override).mayPrepareAgent)
        }
    }

    func testInboxRowsActInPlace() throws {
        let chat = UUID().uuidString, command = UUID().uuidString
        let row = Record(["kind": "command", "state": "recovery", "chatId": chat, "commandId": command])
        XCTAssertEqual(try InboxAction.retry.change(for: row).body?["action"] as? String, "retry")
        XCTAssertEqual(try InboxAction.dismiss.change(for: row).path, "/api/chats/\(chat)/commands/\(command)")
        XCTAssertThrowsError(try InboxAction.dismiss.change(for: Record(["kind": "question"])))
        // a replaced original (cancelled) is never sent again, and a failed update is retried, not dismissed
        XCTAssertThrowsError(try InboxAction.retry.change(for: row.merging(["state": "cancelled"])))
        XCTAssertThrowsError(try InboxAction.dismiss.change(for: row.merging(["state": "failed", "key": "wake_failed:t:\(command)"])))
        let blocked = Record(["kind": "task", "state": "needs_input", "blockerSeq": "12"])
        XCTAssertEqual(try InboxAction.clearBlocker.change(for: blocked).body?["seqs"] as? [String], ["12"])
    }

    func testHeldMessageDecidesOnlyThatMessage() throws {
        let json = """
        {"events":[{"seq":4,"kind":"consent","refs":[{"digest":"\(digest)","message":"41","package":{"objective":"Also run the tests","acceptance":[],"sources":[],
          "message":{"seq":"41","kind":"info"}}}]}]}
        """
        let package = try XCTUnwrap(ConsentPackage(events: try Record(data: Data(json.utf8)).records("events")))
        XCTAssertEqual(package.message, "41")
        let task = Record(["id": UUID().uuidString, "state": "waiting", "reason": "consent", "destination": "device_code", "projectId": UUID().uuidString])
        XCTAssertFalse(Decision.allowProjects.offered(for: task, package: package))
        XCTAssertFalse(Decision.alwaysProject(revision: 0).offered(for: task, package: package))
        let decline = try Decision.decline.change(for: task, package: package, key: "k")
        XCTAssertEqual([decline.path, decline.body?["decision"] as? String, decline.body?["digest"] as? String], ["/api/agent-tasks/\(task.id)/consent", "decline", digest])
        XCTAssertNil(decline.body?["rememberProjects"])
        XCTAssertNil(try XCTUnwrap(ConsentPackage(events: try events(reasons: []))).message)
    }

    func testTaskEventsPageThroughLastSeq() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventPages.self]
        let api = CoreAPI(origin: try Origin("https://example.invalid"), configuration: configuration)
        EventPages.asked = []
        let events = try await api.taskEvents(UUID().uuidString)
        XCTAssertEqual(events.compactMap { $0.number("seq") }, [3, 7, 9, 12, 20])
        XCTAssertEqual(EventPages.asked, ["0", "7", "12"])
        do { _ = try await api.taskEvents("nope"); XCTFail("not a task id") } catch {}
    }
}

final class TaskReadTests: XCTestCase {
    func testSeenStopsAtWhatThePageShows() {
        let events = [Record(["seq": 199]), Record(["seq": 201])]
        // the task was read at 200; 201 (its result) landed during the events read: 201 stays unread
        XCTAssertEqual(TaskRead.seen(task: Record(["lastSeq": 200, "seenSeq": 150]), events: events), 200)
        // the task read again ran past the loaded events: no further than the tail
        XCTAssertEqual(TaskRead.seen(task: Record(["lastSeq": 230, "seenSeq": 150]), events: events), 201)
        XCTAssertNil(TaskRead.seen(task: Record(["lastSeq": 201, "seenSeq": 201]), events: events), "already seen")
        XCTAssertNil(TaskRead.seen(task: Record(["lastSeq": 201]), events: []), "nothing loaded")
    }
}
