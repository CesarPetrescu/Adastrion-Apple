// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

private let v1 = "11111111-1a8e-4c4e-9d0e-5b4f7f1d2a10", v2 = "22222222-1a8e-4c4e-9d0e-5b4f7f1d2a10"
private let fileID = "0b7c3a52-1a8e-4c4e-9d0e-5b4f7f1d2a10", chatID = "6a1f5d0e-2b3c-4d5e-8f9a-0b1c2d3e4f5a"

private final class EditorTransport: URLProtocol {
    nonisolated(unsafe) static var workspace = "one"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var status = 200, body: String
        switch (request.httpMethod ?? "", url.path, url.query ?? "") {
        case ("GET","/api/library/\(fileID)/download","projectId=p&versionId=\(v1)"): body = "one"
        case ("POST","/api/library/upload","baseVersionId=\(v1)&projectId=p&targetFileId=\(fileID)"):
            body = #"{"entries":[{"id":"\#(fileID)","kind":"file","name":"a.md","currentVersionId":"\#(v2)","size":3}]}"#
        case ("POST","/api/library/upload",_):
            status = 409; body = #"{"error":"conflict","message":"Newer version"}"#
        case ("GET","/api/chats/\(chatID)/files/content","path=notes/a.txt"):
            body = #"{"path":"notes/a.txt","size":3,"binary":false,"truncated":false,"content":"\#(Self.workspace)"}"#
        case ("POST","/api/chats/\(chatID)/files/upload","overwrite=1&path=notes"): body = #"{"files":[{"path":"notes/a.txt","size":3}]}"#
        default: status = 404; body = #"{"error":"not_found","message":"\#(url.path)"}"#
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TextDocumentTests: XCTestCase {
    func testSaveSendsBaseAndRefusesSomeoneElsesChange() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EditorTransport.self]
        let api = CoreAPI(origin:try Origin("https://example.invalid"),cookie:"s",configuration:configuration)
        let entry = Record(["id":fileID,"kind":"file","name":"a.md","currentVersionId":v1,"size":3])
        let opened = try await api.openText(.library(entry,LibraryLocation(project:"p")))
        XCTAssertEqual(opened.text,"one")
        let saved = try await api.save(opened,text:"two")
        XCTAssertEqual(saved.base,v2)
        do { _ = try await api.save(saved,text:"три"); XCTFail("Stale base was saved") }
        catch let error as CoreError { XCTAssertEqual(error.code,"conflict") }

        EditorTransport.workspace = "one"
        let file = try await api.openText(.workspace(chat:chatID,path:"notes/a.txt"))
        _ = try await api.save(file,text:"two")
        EditorTransport.workspace = "new"
        do { _ = try await api.save(file,text:"two"); XCTFail("Changed workspace file was overwritten") }
        catch let error as CoreError { XCTAssertEqual(error.status,409) }
        do { _ = try await api.openText(.workspace(chat:chatID,path:"../etc/passwd")); XCTFail("Escaped workspace") } catch is CoreError {}
        XCTAssertThrowsError(try TextDocument.decode(Data([0x61,0x00])))
    }
}
