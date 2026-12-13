// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

private let project = "5d0c8e1a-3b2f-4c6d-9e8f-7a6b5c4d3e2f"

private final class StorageTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let body: String
        switch (request.httpMethod ?? "", url.path, url.query ?? "") {
        case ("POST","/api/projects/\(project)/storage",""): body = #"{"files":[{"path":"storage/a.txt","size":5}]}"#
        case ("GET","/api/projects/\(project)/storage/file","name=a%20b.txt"): body = "Hello"
        default: body = #"{"error":"not_found"}"#
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:body.hasPrefix("{\"error") ? 404 : 200,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ProjectStorageTests: XCTestCase {
    func testStorageUploadAndExactDownload() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StorageTransport.self]
        let api = CoreAPI(origin:try Origin("https://example.invalid"),cookie:"s",configuration:configuration)
        try await api.uploadToStorage(DraftFile(name:"a.txt",data:Data("Hello".utf8),image:false),project:project)
        let data = try await api.storageFile(project:project,name:"a b.txt",size:5)
        XCTAssertEqual(String(data:data,encoding:.utf8),"Hello")
        do { _ = try await api.storageFile(project:project,name:"a b.txt",size:6); XCTFail("Size change accepted") } catch is CoreError {}
        do { _ = try await api.storageFile(project:project,name:"../x",size:1); XCTFail("Path accepted") } catch is CoreError {}
    }
}
