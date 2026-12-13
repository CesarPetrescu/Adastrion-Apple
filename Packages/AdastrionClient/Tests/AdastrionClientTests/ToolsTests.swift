// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

private final class OAuthServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let signedIn = request.value(forHTTPHeaderField:"Cookie") == "ac_session=owner"
        let result = signedIn && url.path == "/api/mcps/oauth/callback" && url.query == "state=s%2Bt&code=a%2Fb" ? "connected" : "failed"
        let response = HTTPURLResponse(url:url,statusCode:302,httpVersion:nil,headerFields:["Location":"/settings?tab=mcps&mcp=" + result])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ToolsTests: XCTestCase {
    private let id = "3f726ff1-512f-44da-a76c-21715d68d1d2"

    func testAccountAndEmailPreferences() throws {
        XCTAssertThrowsError(try AccountChange.me([:]))
        XCTAssertThrowsError(try AccountChange.me(["currentPassword":"x"]))
        XCTAssertEqual(try AccountChange.me(["chromePersistenceDefault":true]).method,"PATCH")
        XCTAssertThrowsError(try AccountChange.password(current:"old",new:"short",confirm:"short",signOutDevices:true))
        XCTAssertThrowsError(try AccountChange.password(current:"old",new:"long enough!",confirm:"different!!",signOutDevices:true))
        let password = try AccountChange.password(current:"old",new:"long enough!",confirm:"long enough!",signOutDevices:false)
        XCTAssertEqual(password.body?["signOutDevices"] as? Bool,false)
        let prefs = Record(["available":true,"enabled":true,"questions":true,"failures":false,"completions":true,"titles":false])
        let email = try AccountChange.email(prefs,set:"failures",to:true)
        XCTAssertEqual(email.method,"PUT")
        XCTAssertEqual(email.body?["failures"] as? Bool,true)
        XCTAssertEqual(email.body?["enabled"] as? Bool,true)
        XCTAssertEqual(email.body?.count,5)
        XCTAssertThrowsError(try AccountChange.email(prefs.merging(["pending":true]),set:"titles",to:true))
        XCTAssertEqual(try AccountChange.email(prefs.merging(["pending":true]),set:"enabled",to:false).body?["enabled"] as? Bool,false)
        XCTAssertThrowsError(try AccountChange.email(prefs.merging(["available":false]),set:"enabled",to:true))
    }

    func testMcpDraftAndActions() throws {
        var draft = McpDraft()
        draft.name = "Tracker"
        draft.url = "https://mcp.example.invalid/mcp"
        draft.auth = "token"
        XCTAssertThrowsError(try draft.change(editing:nil))
        draft.token = "secret"
        draft.headers = #"{"X-Key":"value"}"#
        let created = try draft.change(editing:nil)
        XCTAssertEqual(created.path,"/api/mcps")
        XCTAssertEqual(created.body?["token"] as? String,"secret")
        XCTAssertEqual((created.body?["headers"] as? [String:Any])?["X-Key"] as? String,"value")
        draft.headers = #"{"X-Key":1}"#
        XCTAssertThrowsError(try draft.change(editing:nil))
        let saved = Record(["id":id,"name":"Tracker","url":draft.url,"auth":"token","hasSecret":true,"status":"connected","toolCount":1])
        var edit = McpDraft(saved)
        XCTAssertEqual(edit.auth,"token")
        let put = try edit.change(editing:saved)
        XCTAssertEqual(put.method,"PUT")
        XCTAssertNil(put.body?["token"])
        edit.url = "ftp://example.invalid"
        XCTAssertThrowsError(try edit.change(editing:saved))
        XCTAssertEqual(try McpAction.test.change(for:saved).path,"/api/mcps/\(id)/test")
        XCTAssertThrowsError(try McpAction.signIn.change(for:saved))
        XCTAssertEqual(try McpAction.remove.change(for:saved).method,"DELETE")
        XCTAssertEqual(McpAction.status(saved),"Connected · 1 tool")
    }

    func testMcpEditKeepsCredentialsOnlyAtTheSameAddress() throws {
        let saved = Record(["id":id,"name":"Tracker","url":"https://mcp.example.invalid/mcp","auth":"token","hasSecret":true,"hasHeaders":true])
        var edit = McpDraft(saved)
        XCTAssertTrue(edit.keeps(saved) == (true,true))
        XCTAssertNil(try edit.change(editing:saved).body?["headers"])
        edit.url = "https://other.example.invalid/mcp"
        XCTAssertTrue(edit.keeps(saved) == (false,false))
        XCTAssertThrowsError(try edit.change(editing:saved))
        edit.token = "new"
        XCTAssertThrowsError(try edit.change(editing:saved))
        edit.headers = "{}"
        XCTAssertEqual((try edit.change(editing:saved).body?["headers"] as? [String:Any])?.count,0)
        var oauth = McpDraft(saved.merging(["auth":"oauth","clientId":"app"]))
        var switched = McpDraft(saved)
        switched.auth = "oauth"
        XCTAssertFalse(switched.keeps(saved).secret)
        oauth.headers = "{}"
        oauth.url = "https://other.example.invalid/mcp"
        let moved = saved.merging(["auth":"oauth"])
        XCTAssertThrowsError(try oauth.change(editing:moved))
        oauth.clientId = ""
        XCTAssertNoThrow(try oauth.change(editing:moved))
    }

    func testMcpAddressIsComparedByBytesLikeCore() throws {
        // the same text composed and decomposed: equal to Swift's ==, a different address to Core
        let saved = Record(["id":id,"name":"Café","url":"https://mcp.example.invalid/caf\u{E9}","auth":"token","hasSecret":true,"hasHeaders":true])
        var edit = McpDraft(saved)
        edit.url = "https://mcp.example.invalid/cafe\u{301}"
        XCTAssertEqual(edit.url, saved.text("url"))
        XCTAssertFalse(edit.sameAddress(saved))
        XCTAssertTrue(edit.keeps(saved) == (false,false))
        edit.token = "new"
        XCTAssertThrowsError(try edit.change(editing:saved))
        edit.url = " https://mcp.example.invalid/caf\u{E9} "
        XCTAssertTrue(edit.sameAddress(saved))
        XCTAssertNil(try edit.change(editing:saved).body?["headers"])
    }

    func testOAuthCallbackIsFinishedBySignedInSession() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OAuthServer.self]
        let api = CoreAPI(origin:try Origin("https://example.invalid"),cookie:"owner",configuration:config)
        let ok = try await api.finishMcpOAuth(URL(string:"https://example.invalid/api/mcps/oauth/callback?state=s%2Bt&code=a%2Fb")!)
        XCTAssertTrue(ok)
        let wrong = try await api.finishMcpOAuth(URL(string:"https://example.invalid/api/mcps/oauth/callback?state=other")!)
        XCTAssertFalse(wrong)
        for address in ["https://elsewhere.invalid/api/mcps/oauth/callback?state=s","https://example.invalid/api/mcps?state=s",
                        "https://example.invalid/api/mcps/oauth/callback?code=c"] {
            do { _ = try await api.finishMcpOAuth(URL(string:address)!); XCTFail(address) } catch is CoreError {}
        }
    }

    func testGitKeysAndConnections() throws {
        let key = Record(["id":id,"canManage":true])
        let create = try GitKeyAction.create(name:" Deploy ",projectID:"").change()
        XCTAssertEqual(create.body?["name"] as? String,"Deploy")
        XCTAssertTrue(create.body?["projectId"] is NSNull)
        XCTAssertEqual(try GitKeyAction.delete.change(for:key).method,"DELETE")
        XCTAssertThrowsError(try GitKeyAction.delete.change(for:key.merging(["canManage":false])))
        XCTAssertEqual(try GitKeyAction.checkHost(host:"git.example.invalid",port:"22").change(for:key).body?["port"] as? Int,22)
        XCTAssertThrowsError(try GitKeyAction.checkHost(host:"git.example.invalid",port:"0").change(for:key))
        var draft = SshDraft()
        draft.alias = "Box"
        draft.host = "box.example.invalid"
        draft.trustFirst = true
        let add = try draft.change(key:key,editing:nil)
        XCTAssertEqual(add.body?["alias"] as? String,"box")
        XCTAssertEqual(add.body?["trustFirst"] as? Bool,true)
        let saved = Record(["id":id,"alias":"box","host":"box.example.invalid","port":2222,"user":"git","revision":3,
                            "hostKeys":[["type":"ssh-ed25519","key":"AAAA"]]])
        let edit = try SshDraft(saved).change(key:key,editing:saved)
        XCTAssertEqual(edit.body?["expectedRevision"] as? Int,3)
        XCTAssertEqual(edit.body?["hostKeys"] as? String,"ssh-ed25519 AAAA")
        XCTAssertEqual(edit.body?["trustFirst"] as? Bool,false)
        XCTAssertEqual(try GitKeyAction.removeConnection(saved).change(for:key).path,"/api/git-keys/\(id)/connections/\(id)")
    }

    func testApiKeysShowTheSecretOnce() throws {
        let create = try ApiKeyAction.create(name:"Scripts",dailyTokenCap:5000,models:nil,expiryDays:90).change()
        XCTAssertEqual(create.body?["expiryDays"] as? Int,90)
        XCTAssertNil(create.body?["allowedModelIds"])
        XCTAssertThrowsError(try ApiKeyAction.create(name:"Scripts",dailyTokenCap:nil,models:[],expiryDays:7).change())
        let key = Record(["id":id,"revision":2,"prefix":"adk_AbCd1234"])
        XCTAssertEqual(try ApiKeyAction.rotate.change(for:key).body?["expectedRevision"] as? Int,2)
        XCTAssertEqual(try ApiKeyAction.revoke.change(for:key).method,"DELETE")
        let secret = "adk_AbCd1234" + String(repeating:"x",count:32)
        let reply = Record(["key":key.fields,"secret":secret])
        XCTAssertEqual(try ApiKeyAction.secret(from:reply).secret,secret)
        XCTAssertThrowsError(try ApiKeyAction.secret(from:reply.merging(["secret":"adk_other"])))
        XCTAssertThrowsError(try ApiKeyAction.secret(from:reply.merging(["secret":"adk_ZZZZ1234" + String(repeating:"x",count:32)])))
        XCTAssertTrue(ApiKeyAction.uncertain(URLError(.networkConnectionLost)))
        XCTAssertTrue(ApiKeyAction.uncertain(CoreError("Bad gateway",status:502)))
        XCTAssertTrue(ApiKeyAction.uncertain(CoreError("The new key could not be verified.")))
        XCTAssertFalse(ApiKeyAction.uncertain(CoreError("Stale",status:409)))
    }

    func testMemories() throws {
        let memory = Record(["id":id,"revision":4])
        XCTAssertEqual(try MemoryAction.create(" Likes tea ").change().body?["content"] as? String,"Likes tea")
        XCTAssertEqual(try MemoryAction.create("Note").change(project:id).path,"/api/projects/\(id)/memories")
        XCTAssertThrowsError(try MemoryAction.create("  ").change())
        XCTAssertEqual(try MemoryAction.edit("Tea").change(for:memory).body?["revision"] as? Int,4)
        XCTAssertEqual(try MemoryAction.forget.change(for:memory).query["revision"],"4")
        XCTAssertEqual(try MemoryAction.restore.change(for:memory).path,"/api/memories/\(id)/restore")
        let merge = try MemoryAction.review("merge").change(for:memory,other:Record(["revision":7]))
        XCTAssertEqual(merge.body?["otherRevision"] as? Int,7)
        XCTAssertNil(try MemoryAction.review("keep").change(for:memory,other:Record(["revision":7])).body?["otherRevision"])
        XCTAssertThrowsError(try MemoryAction.review("explode").change(for:memory))
        XCTAssertEqual(MemoryAction.title(Record(["reason":"duplicate"])),"Same thing twice")
    }

    func testResearchConnectionAndRuns() throws {
        XCTAssertEqual(ResearchAction.ledgerOrigin("Ledger.Example.invalid/"),"https://ledger.example.invalid")
        XCTAssertEqual(ResearchAction.ledgerOrigin("https://ledger.example.invalid:8443"),"https://ledger.example.invalid:8443")
        XCTAssertNil(ResearchAction.ledgerOrigin("http://ledger.example.invalid"))
        XCTAssertNil(ResearchAction.ledgerOrigin("https://ledger.example.invalid/path"))
        XCTAssertEqual(try ResearchAction.connect(url:"ledger.example.invalid",key:" k ").change().body?["apiKey"] as? String,"k")
        XCTAssertThrowsError(try ResearchAction.options(["windowStart":"09:00"]).change())
        XCTAssertEqual(try ResearchAction.options(["concurrency":2]).change().method,"PATCH")
        XCTAssertTrue(try ResearchAction.link(slug:"papers",project:nil).change().body?["projectId"] is NSNull)
        XCTAssertThrowsError(try ResearchAction.link(slug:"Bad Slug",project:nil).change())
        let run = Record(["id":id,"state":"ended","outcome":"accepted","publishedPaths":[String]()])
        XCTAssertThrowsError(try ResearchAction.stop.change(for:run))
        let follow = try ResearchAction.follow(title:"More",objective:"Add sources",acceptance:"One\n\nTwo").change(for:run)
        XCTAssertEqual(follow.body?["acceptance"] as? [String],["One","Two"])
        XCTAssertEqual(try ResearchAction.publish(["outputs/a.md"]).change(for:run).path,"/api/research/\(id)/publish")
        XCTAssertThrowsError(try ResearchAction.publish(["a"]).change(for:run.merging(["publishedPaths":["a"]])))
        XCTAssertEqual(ResearchAction.state(run),"Accepted")
    }

    func testAccessWrites() throws {
        let line = Record(["permission":"web_content","setting":"ask","revision":2])
        XCTAssertThrowsError(try AccessAction.rule(line,option:"allowAlways",confirmed:false).change())
        let allow = try AccessAction.rule(line,option:"allowToday",confirmed:true).change()
        XCTAssertEqual(allow.body?["until"] as? String,"today")
        XCTAssertEqual(allow.body?["confirmed"] as? [String],["web"])
        let ask = try AccessAction.rule(line,option:"ask",confirmed:false).change()
        XCTAssertNil(ask.body?["confirmed"])
        XCTAssertEqual(ask.body?["expectedRevision"] as? Int,2)
        XCTAssertThrowsError(try AccessAction.rule(Record(["permission":"decide","revision":1]),option:"deny",confirmed:false).change())
        XCTAssertEqual(try AccessAction.pause(true,revision:5).change().path,"/api/access/pause")
        XCTAssertThrowsError(try AccessAction.retention(14,revision:1).change())
        XCTAssertEqual(AccessAction.option(of:Record(["permission":"chat_post","setting":"allow","expiresAt":"2026-12-13T10:00:00Z"])),"allowToday")
        // a timed computer-work Allow made permanent: Core asks nothing, so neither the picker nor the request does
        let timed = Record(["permission":"code_work","setting":"allow","expiresAt":"2026-12-13T10:00:00Z","revision":3])
        XCTAssertFalse(AccessAction.needsConfirmation(timed,option:"allowAlways"))
        XCTAssertNil(try AccessAction.rule(timed,option:"allowAlways",confirmed:false).change().body?["confirmed"])
        XCTAssertTrue(AccessAction.needsConfirmation(line,option:"allowHour"))
        XCTAssertFalse(AccessAction.needsConfirmation(line,option:"deny"))
        XCTAssertFalse(AccessAction.needsConfirmation(Record(["permission":"chat_post","setting":"ask"]),option:"allowAlways"))
    }

    func testAdminActions() throws {
        let user = Record(["id":id,"name":"Ada","email":"ada@example.invalid","isAdmin":false,"disabled":false])
        XCTAssertThrowsError(try AdminAction.createUser(name:"B",email:"b@example.invalid",password:"short",admin:false).change())
        XCTAssertEqual(try AdminAction.createUser(name:"B",email:"b@example.invalid",password:"long enough!",admin:false).change().path,"/api/admin/users")
        let update = try AdminAction.update(user,name:"Ada",email:"ADA@example.invalid ",admin:true,enabled:false).change()
        XCTAssertEqual(update.body?.count,2)
        XCTAssertEqual(update.body?["disabled"] as? Bool,true)
        XCTAssertThrowsError(try AdminAction.update(user,name:"Ada",email:"ada@example.invalid",admin:false,enabled:true).change())
        XCTAssertEqual(try AdminAction.signOut(user).change().path,"/api/admin/users/\(id)/sign-out")
        XCTAssertThrowsError(try AdminAction.sandboxLimit(51).change())
        XCTAssertEqual(try AdminAction.atlasReach("pilot",revision:3).change().body?["expectedRevision"] as? Int,3)
        let both = try AdminAction.codeReplies(perAccount:3,server:40,revision:7).change()
        XCTAssertEqual(both.method,"PATCH")
        XCTAssertEqual(both.body?["expectedRevision"] as? Int,7)
        XCTAssertEqual(both.body?["repliesPerAccount"] as? Int,3)
        XCTAssertEqual(both.body?["repliesServer"] as? Int,40)
        let one = try AdminAction.codeReplies(perAccount:3,server:nil,revision:7).change()
        XCTAssertEqual(one.body?.count,2)
        XCTAssertNil(one.body?["repliesServer"])
        XCTAssertThrowsError(try AdminAction.codeReplies(perAccount:nil,server:nil,revision:7).change())
        XCTAssertThrowsError(try AdminAction.codeReplies(perAccount:101,server:nil,revision:7).change())
        XCTAssertEqual(try AdminAction.verified(userID:id,on:true).change().method,"PATCH")
        XCTAssertThrowsError(try AdminAction.apiPolicy(enabled:nil,maxKeys:nil,revision:1).change())
        XCTAssertEqual(try AdminAction.lookup(" AD-123 ").change().body?["reference"] as? String,"AD-123")
    }
}
