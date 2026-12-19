// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

private final class FixtureTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let address = request.url!
        let cookie = request.value(forHTTPHeaderField: "Cookie")
        var headers = ["Content-Type":"application/json"]
        var status = 200
        let body: String
        switch (request.httpMethod, address.path) {
        case ("POST", "/api/auth/login") where cookie == nil,
             ("POST", "/api/auth/register") where cookie == nil:
            headers["Set-Cookie"] = "ac_session=first-session; Path=/; Secure; HttpOnly; SameSite=Lax, ac_known=other; Path=/api/auth; HttpOnly"
            body = #"{"user":{"id":"first"},"logoutReceipt":"receipt"}"#
        case ("GET", "/api/models/health") where cookie == "ac_session=first-session":
            if request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                status = 503
                body = "{}"
            } else {
                body = #"{"SmartModel":{"state":"up","ms":123}}"#
            }
        case ("GET", "/api/auth/me") where cookie == "ac_session=first-session":
            body = #"{"user":{"id":"first"}}"#
        case ("POST","/api/chats/3f726ff1-512f-44da-a76c-21715d68d1d2/files/upload") where address.query == "path=inputs":
            body = #"{"files":[{"size":5,"path":"inputs/notes.md"}]}"#
        case ("GET","/api/file-transfers/f98c2def-ee18-4231-8c93-22d07f95fd30/download"):
            body = "Hello"
        case ("POST", "/api/chats/one/uploads") where cookie == "ac_session=first-session":
            guard request.value(forHTTPHeaderField:"Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true else {
                client?.urlProtocol(self, didFailWithError:CoreError("Missing boundary"))
                return
            }
            body = #"{"files":[{"name":"12345678-notes.md"}]}"#
        default:
            status = 401
            body = #"{"error":"unauthorized","message":"Sign in again."}"#
        }
        let response = HTTPURLResponse(url:address,statusCode:status,httpVersion:nil,headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CoreAPITests: XCTestCase {
    private func api(_ cookie: String = "") throws -> CoreAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureTransport.self]
        return CoreAPI(origin:try Origin("https://example.invalid"),cookie:cookie,configuration:configuration)
    }

    @MainActor func testHealthFallbackUsesSessionAndStopsOnCancellation() async throws {
        let client = try api("first-session")
        let observation = Task {
            var labels = [String]()
            await client.watchModelHealth { snapshot in
                labels.append(snapshot.object("SmartModel").healthLabel)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return labels
        }
        let labels = await observation.value
        XCTAssertEqual(labels, ["Online · 123 ms"])
    }

    func testWorkspaceUploadAndBoundedExport() async throws {
        let client = try api("first-session")
        let chat = "3f726ff1-512f-44da-a76c-21715d68d1d2"
        let doc = DraftFile(name:"notes.md",data:Data("Hello".utf8),image:false)
        try await client.workspaceUpload(doc,chat:chat,path:"inputs")
        let transfer = Record(["sourceChatId":chat,"state":"completed","size":5,"id":"f98c2def-ee18-4231-8c93-22d07f95fd30"])
        let data = try await client.exportTransfer(transfer,chat:chat)
        XCTAssertEqual(data,doc.data)
        for invalid in [transfer.merging(["size":6]),transfer.merging(["state":"cancelled"]),
                        transfer.merging(["destinationChatId":UUID().uuidString])] {
            do {
                _ = try await client.exportTransfer(invalid,chat:chat)
                XCTFail("Invalid export was accepted")
            } catch is CoreError {}
        }
    }

    func testRegistrationReceivesNewSession() async throws {
        let (result, cookie) = try await api().register(name: "Example", email: "sample@example.invalid", password: "example-fixture")
        XCTAssertEqual(result.object("user").id, "first")
        XCTAssertEqual(cookie, "first-session")
    }

    func testSessionAndUploadStayWithTheirAccount() async throws {
        let signedOut = try api()
        let (login, token) = try await signedOut.login(email:"test@example.invalid",password:"sample")
        XCTAssertEqual(token, "first-session")
        let signedIn = try api(token)
        let account = try await signedIn.call("/api/auth/me")
        XCTAssertEqual(account.object("user").id, login.object("user").id)
        let document = DraftFile(name:"notes.md",data:Data("Hello".utf8),image:false)
        let name = try await signedIn.upload(document,to:"one")
        XCTAssertEqual(name,"12345678-notes.md")
        do {
            _ = try await signedOut.call("/api/auth/me")
            XCTFail("Session leaked to a different client")
        } catch let error as CoreError {
            XCTAssertEqual(error.status,401)
            XCTAssertEqual(error.code,"unauthorized")
        }
    }

    func testPromptWithPhotoAndTextFile() throws {
        var doc = DraftFile(name:"notes.md",data:Data(),image:false)
        doc.uploadedName = "12345678-notes.md"
        var draft = PromptDraft()
        draft.files = [DraftFile(name:"Photo.jpg",data:Data([1,2,3]),image:true), doc]
        draft.followUp = true
        let prompt = try draft.body(for:Record(["mode":"chat"]),controller:Controller(kind:"ios",id:"a"),device:nil,running:true)
        XCTAssertEqual(prompt["attachments"] as? [String],["12345678-notes.md"])
        XCTAssertEqual(prompt["images"] as? [[String:String]], [["data":"AQID","mimeType":"image/jpeg"]])
        XCTAssertNil(prompt["client"])
        XCTAssertEqual(prompt["behavior"] as? String,"followUp")
    }
}
