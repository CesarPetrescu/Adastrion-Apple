// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

/// Answers a photo upload with the account and a move with a conflict naming the chats that share its workspace.
private final class PlaceServer: URLProtocol {
    nonisolated(unsafe) static var seen: [(method: String, path: String, type: String, body: Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; body.append(buffer, count: n) }
            stream.close()
        }
        Self.seen.append((request.httpMethod ?? "GET", url.path, request.value(forHTTPHeaderField: "Content-Type") ?? "", body))
        let (status, json): (Int, String) = switch url.path {
        case "/api/auth/me/avatar": (200, #"{"user":{"id":"3f726ff1-512f-44da-a76c-21715d68d1d2","avatarVersion":"v2"}}"#)
        default: (409, #"{"error":"workspace_busy","message":"Shared.","chats":[{"chatId":"3f726ff1-512f-44da-a76c-21715d68d1d2","chatTitle":"A"},{"chatId":"6a1f3c84-9d2e-4b7a-8c11-2f0e5d4b9a77","chatTitle":"B"}]}"#)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AccessPlaceTests: XCTestCase {
    private let id = "3f726ff1-512f-44da-a76c-21715d68d1d2"
    private let other = "6a1f3c84-9d2e-4b7a-8c11-2f0e5d4b9a77"

    private func api() throws -> CoreAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlaceServer.self]
        return CoreAPI(origin: try Origin("https://core.example"), cookie: "owner", configuration: config)
    }

    func testPlaceLineWritesItsScopeCoworkerAndRuleId() throws {
        let line = Record(["permission": "web_content", "setting": "ask", "revision": 3, "ruleId": other, "confirm": "web"])
        let scope = ["level": "project", "projectId": id]
        XCTAssertThrowsError(try AccessAction.place(line, scope: scope, coworker: nil, option: "allowAlways", confirmed: false).change())
        let allow = try AccessAction.place(line, scope: scope, coworker: ["projectAgentOf": id], option: "allowAlways", confirmed: true).change()
        XCTAssertEqual(allow.path, "/api/access/rule")
        XCTAssertEqual(allow.body?["scope"] as? [String: String], scope)
        XCTAssertEqual(allow.body?["coworker"] as? [String: String], ["projectAgentOf": id])
        XCTAssertEqual(allow.body?["confirmed"] as? [String], ["web"])
        XCTAssertEqual(allow.body?["ruleId"] as? String, other)
        XCTAssertEqual(allow.body?["expectedRevision"] as? Int, 3)
        let fresh = try AccessAction.place(Record(["permission": "chat_post", "setting": "inherit", "revision": 0]), scope: ["level": "room", "roomId": id],
                                           coworker: nil, option: "deny", confirmed: false).change()
        XCTAssertTrue(fresh.body?["ruleId"] is NSNull)
        XCTAssertThrowsError(try AccessAction.place(line, scope: ["level": "project", "projectId": "x"], coworker: nil, option: "ask", confirmed: false).change())
        XCTAssertThrowsError(try AccessAction.place(line.merging(["applies": false]), scope: scope, coworker: nil, option: "ask", confirmed: false).change())
    }

    func testExceptionsAreWrittenWhereTheyAreAndReset() throws {
        let rule = Record(["id": id, "permission": "chat_post", "level": "room", "scopeId": other, "policy": "allow", "revision": 2,
                           "coworker": ["profileId": other, "name": "Atlas"]])
        let deny = try AccessAction.exception(rule, option: "deny", confirmed: false).change()
        XCTAssertEqual(deny.body?["scope"] as? [String: String], ["level": "room", "roomId": other])
        XCTAssertEqual(deny.body?["coworker"] as? [String: String], ["profileId": other])
        XCTAssertEqual(deny.body?["ruleId"] as? String, id)
        XCTAssertEqual(AccessAction.option(of: rule), "allowAlways")
        XCTAssertThrowsError(try AccessAction.exception(rule.merging(["level": "room", "scopeId": ""]), option: "ask", confirmed: false).change())
        let reset = try AccessAction.reset([rule]).change()
        XCTAssertEqual(reset.path, "/api/access/rules/reset")
        XCTAssertEqual((reset.body?["rules"] as? [[String: Any]])?.first?["expectedRevision"] as? Int, 2)
        XCTAssertThrowsError(try AccessAction.reset([]).change())
    }

    func testAutonomyLimitsAndProjectOwner() throws {
        let autonomy = Record(["setting": "off", "revision": 4])
        XCTAssertThrowsError(try AccessAction.autonomy(autonomy, coworker: nil, option: "onAlways", confirmed: false).change())
        let on = try AccessAction.autonomy(autonomy, coworker: id, option: "onToday", confirmed: true).change()
        XCTAssertEqual(on.body?["setting"] as? String, "on")
        XCTAssertEqual(on.body?["until"] as? String, "today")
        XCTAssertEqual(on.body?["confirmed"] as? [String], ["autonomy"])
        XCTAssertEqual(on.body?["coworker"] as? [String: String], ["profileId": id])
        XCTAssertThrowsError(try AccessAction.autonomy(autonomy, coworker: nil, option: "inherit", confirmed: false).change())
        XCTAssertTrue(AccessAction.autonomyNeedsConfirmation("inherit", allOn: true))
        XCTAssertFalse(AccessAction.autonomyNeedsConfirmation("off", allOn: true))
        XCTAssertEqual(AccessAction.autonomyOption(of: Record(["setting": "on", "expiresAt": "2026-12-14T10:00:00Z"])), "onToday")

        let cap = try AccessAction.cap("postsPerHour", setting: "limit", limit: 50, revision: 1, coworker: nil).change()
        XCTAssertEqual(cap.path, "/api/access/caps")
        XCTAssertEqual((cap.body?["postsPerHour"] as? [String: Any])?["limit"] as? Int, 50)
        XCTAssertThrowsError(try AccessAction.cap("dailyTokens", setting: "limit", limit: 9_999, revision: 1, coworker: nil).change())
        XCTAssertThrowsError(try AccessAction.cap("dailyTokens", setting: "inherit", limit: nil, revision: 1, coworker: nil).change())
        XCTAssertNotNil(try AccessAction.cap("dailyTokens", setting: "inherit", limit: nil, revision: 1, coworker: id).change().body?["coworker"])

        XCTAssertThrowsError(try AccessAction.owner(project: id, key: "autonomy", value: "everyone", revision: 1, confirmed: false).change())
        let everyone = try AccessAction.owner(project: id, key: "autonomy", value: "everyone", revision: 1, confirmed: true).change()
        XCTAssertEqual(everyone.body?["confirmed"] as? [String], ["everyone"])
        let limit = try AccessAction.owner(project: id, key: "export", value: "deny", revision: 2, confirmed: false).change()
        XCTAssertEqual(limit.path, "/api/access/projects/\(id)/owner")
        XCTAssertEqual(limit.body?["limits"] as? [String: String], ["export": "deny"])
        XCTAssertThrowsError(try AccessAction.owner(project: id, key: "code_work", value: "deny", revision: 1, confirmed: false).change())
        XCTAssertEqual(AccessAction.recordQuery(coworker: ["profileId": id], before: 40), ["limit": "50", "profileId": id, "before": "40"])
    }

    func testCoworkerLogins() throws {
        let add = try AccessAction.addLogin(coworker: id, name: " GitHub ", kind: "token", username: "me", site: "github.com", note: "", secret: "s3cret").change()
        XCTAssertEqual(add.path, "/api/access/coworkers/\(id)/logins")
        XCTAssertEqual(add.body?["name"] as? String, "GitHub")
        XCTAssertNil(add.body?["username"])
        XCTAssertNil(add.body?["note"])
        XCTAssertEqual(add.body?["confirmedNotMine"] as? Bool, true)
        XCTAssertNotNil(add.body?["requestKey"])
        XCTAssertThrowsError(try AccessAction.addLogin(coworker: id, name: "x", kind: "cookie", username: "", site: "", note: "", secret: "s").change())
        let login = Record(["id": other, "revision": 3])
        XCTAssertEqual(try AccessAction.replaceLogin(login, secret: "new").change().body?["expectedRevision"] as? Int, 3)
        XCTAssertThrowsError(try AccessAction.replaceLogin(login, secret: "").change())
        XCTAssertEqual(try AccessAction.removeLogin(login).change().method, "DELETE")
    }

    func testNodeActionsFollowTheNodeState() throws {
        let local = Record(["id": "local", "state": "active", "running": 2, "starting": 0, "relayRegistered": false])
        let worker = Record(["id": "worker-1", "state": "active", "running": 1, "starting": 1, "cap": 4, "relayRegistered": true])
        XCTAssertEqual(NodeAction.available(local), [.cap])
        XCTAssertEqual(NodeAction.available(worker), [.cap, .drain])
        XCTAssertEqual(NodeAction.available(worker.merging(["state": "draining", "drained": true])), [.endDrain, .disable])
        XCTAssertEqual(NodeAction.available(worker.merging(["relayRegistered": false])), [])
        XCTAssertEqual(NodeAction.status(worker.merging(["state": "disabled"])), "Off")
        XCTAssertEqual(NodeAction.free(worker, serverCap: 6), 2)
        XCTAssertEqual(try NodeAction.drain.change(for: worker, force: true).body?["mode"] as? String, "force")
        XCTAssertTrue(try NodeAction.cap.change(for: worker).body?["cap"] is NSNull)
        XCTAssertThrowsError(try NodeAction.cap.change(for: worker, cap: 9000))
        XCTAssertThrowsError(try NodeAction.drain.change(for: local))
        let down = worker.merging(["state": "down", "generation": other])
        XCTAssertThrowsError(try NodeAction.confirmPowerOff.change(for: down))
        XCTAssertEqual(try NodeAction.confirmPowerOff.change(for: down, confirmed: true).body?["confirmation"] as? String, NodeAction.powerOffText)
        XCTAssertEqual(NodeAction.targets([local, worker], for: Record(["node": "worker-1", "state": "running"]), serverCap: 6).map { $0.text("id") }, ["local"])
        XCTAssertNoThrow(try NodeAction.activated(Record(["state": "active", "checks": [["name": "driver", "ok": true]]])))
        XCTAssertThrowsError(try NodeAction.activated(Record(["state": "disabled", "checks": [["name": "cleanup", "ok": false]]])))
        XCTAssertThrowsError(try NodeAction.move(id, to: "worker-1", force: false, group: [other]))
        guard case .done(let words) = try NodeAction.moved(status: 200, reply: Record(["chats": [["chatId": id, "outcome": "continuing"]]]), sent: [id]) else { return XCTFail() }
        XCTAssertEqual(words, "1 continuing · 0 scheduled for next start")
    }

    func testMoveConflictNamesTheGroupAndPhotoUploadsOneJpeg() async throws {
        PlaceServer.seen = []
        let api = try api()
        guard case .group(let chats) = try await api.moveSandbox(try NodeAction.move(id, to: "local", force: false)) else { return XCTFail() }
        XCTAssertEqual(chats.count, 2)
        let both = try NodeAction.move(id, to: "local", force: false, group: [id, other])
        do { _ = try await api.moveSandbox(both); XCTFail() } catch {}
        XCTAssertEqual(PlaceServer.seen.last?.path, "/api/admin/sandboxes/\(id)/move")

        XCTAssertThrowsError(try ProfilePhoto.form(Data("PNG".utf8), boundary: "b"))
        let user = try await api.setProfilePhoto(Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2]))
        XCTAssertEqual(user.text("avatarVersion"), "v2")
        let upload = try XCTUnwrap(PlaceServer.seen.last)
        XCTAssertEqual(upload.method, "POST")
        XCTAssertTrue(upload.type.hasPrefix("multipart/form-data; boundary="))
        let text = String(decoding: upload.body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"profile.jpg\"\r\nContent-Type: image/jpeg"))
        _ = try await api.setProfilePhoto(nil)
        XCTAssertEqual(PlaceServer.seen.last?.method, "DELETE")
    }

    func testAdminApiLimitsLedgerAndKeyLimit() throws {
        let cap = try AdminAction.apiAccount(userID: id, cap: nil, revision: 2).change()
        XCTAssertEqual(cap.path, "/api/admin/users/\(id)/api-keys")
        XCTAssertTrue(cap.body?["overrideDailyTokenCap"] is NSNull)
        XCTAssertEqual(try AdminAction.apiAccount(userID: id, cap: 0, revision: 2).change().body?["overrideDailyTokenCap"] as? Int, 0)
        XCTAssertThrowsError(try AdminAction.apiAccount(userID: id, cap: 2_000_000_001, revision: 2).change())
        XCTAssertEqual(try AdminAction.revokeApiKeys(userID: id).change().path, "/api/admin/users/\(id)/api-keys/revoke-all")
        let options: [String: Any] = ["harness": "pi", "model": "m", "concurrency": 2, "windowStart": "", "windowEnd": "", "timeZone": "UTC"]
        let save = try AdminAction.ledgerSave(url: "https://ledger.example.com/", key: " ", options: options).change()
        XCTAssertEqual(save.body?["url"] as? String, "https://ledger.example.com")
        XCTAssertNil(save.body?["apiKey"])
        XCTAssertEqual(try AdminAction.ledgerSave(url: "https://ledger.example.com", key: "k", options: options).change().body?["apiKey"] as? String, "k")
        XCTAssertThrowsError(try AdminAction.ledgerSave(url: "http://ledger.example.com", key: "", options: options).change())
        XCTAssertTrue(try AdminAction.ledgerRoute(slug: "research", userID: nil).change().body?["userId"] is NSNull)
        XCTAssertThrowsError(try AdminAction.ledgerRoute(slug: "Bad Slug", userID: id).change())
        let key = Record(["id": id, "revision": 5])
        XCTAssertEqual(try ApiKeyAction.limit(100_000).change(for: key).body?["dailyTokenCap"] as? Int, 100_000)
        XCTAssertThrowsError(try ApiKeyAction.limit(0).change(for: key))
    }
}
