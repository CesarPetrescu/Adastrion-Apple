// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AdastrionClient

private let v1 = "11111111-1a8e-4c4e-9d0e-5b4f7f1d2a10", v2 = "22222222-1a8e-4c4e-9d0e-5b4f7f1d2a10"
private let fileID = "0b7c3a52-1a8e-4c4e-9d0e-5b4f7f1d2a10", chatID = "6a1f5d0e-2b3c-4d5e-8f9a-0b1c2d3e4f5a"

private final class EditorTransport: URLProtocol {
    /// The library's newest version id and its text.
    nonisolated(unsafe) static var library = (v1, "one")
    /// The workspace file's bytes; `precondition` is whether the server reports sha256 and takes baseSha256.
    nonisolated(unsafe) static var workspace = Data("one".utf8)
    nonisolated(unsafe) static var precondition = true
    nonisolated(unsafe) static var uploads: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var status = 200, body = Data()
        let json = { (text: String) in body = Data(text.utf8) }
        let file = Self.workspace, digest = TextDocument.digest(file)
        switch (request.httpMethod ?? "", url.path, url.query ?? "") {
        case ("GET","/api/library/\(fileID)/versions","projectId=p"):
            let versions = [#"{"id":"\#(v1)","version":1,"size":3}"#] + (Self.library.0 == v2 ? [#"{"id":"\#(v2)","version":2,"size":3}"#] : [])
            json(#"{"versions":["# + versions.joined(separator:",") + "]}")
        case ("GET","/api/library/\(fileID)/download","projectId=p&versionId=\(Self.library.0)"): json(Self.library.1)
        case ("POST","/api/library/upload","baseVersionId=\(Self.library.0)&projectId=p&targetFileId=\(fileID)"):
            Self.library = (v2, "two")
            json(#"{"entries":[{"id":"\#(fileID)","kind":"file","name":"a.md","currentVersionId":"\#(v2)","size":3}]}"#)
        case ("POST","/api/library/upload",_):
            status = 409; json(#"{"error":"file_changed","message":"Newer version"}"#)
        case ("GET","/api/chats/\(chatID)/files/content",let query):
            var reply: [String:Any] = ["path":query.replacingOccurrences(of:"path=",with:"").removingPercentEncoding ?? "",
                                       "size":file.count,"binary":false,"truncated":false,"content":String(decoding:file,as:UTF8.self)]
            if Self.precondition { reply["sha256"] = digest }
            body = try! JSONSerialization.data(withJSONObject:reply)
        case ("GET","/api/chats/\(chatID)/files/raw",_): body = file
        case ("POST","/api/chats/\(chatID)/files/upload",let query):
            Self.uploads.append(query)
            let fields = Dictionary(uniqueKeysWithValues:query.split(separator:"&").map { pair -> (String, String) in
                let kv = pair.split(separator:"=",maxSplits:1).map(String.init)
                return (kv[0], kv.count > 1 ? kv[1].removingPercentEncoding ?? kv[1] : "")
            })
            if let base = fields["baseSha256"], Self.precondition {
                guard base == digest else { status = 409; json(#"{"error":"file_changed","message":"Changed"}"#); break }
                body = try! JSONSerialization.data(withJSONObject:["files":[["path":fields["file"] ?? "","size":3]]])
            } else {
                json(#"{"files":[{"path":"\#(fields["path"] ?? "")/a.txt","size":3}]}"#)
            }
        default: status = 404; json(#"{"error":"not_found","message":"\#(url.path)"}"#)
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TextDocumentTests: XCTestCase {
    private func api() throws -> CoreAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EditorTransport.self]
        return CoreAPI(origin:try Origin("https://example.invalid"),cookie:"s",configuration:configuration)
    }

    func testLibrarySaveRefusesAStaleBaseAndReloadOpensTheNewestVersion() async throws {
        let api = try api()
        EditorTransport.library = (v1, "one")
        let entry = Record(["id":fileID,"kind":"file","name":"a.md","currentVersionId":v1,"size":3])
        let opened = try await api.openText(.library(entry,LibraryLocation(project:"p")))
        XCTAssertEqual(opened.text,"one")
        // someone else publishes v2 while this editor still holds v1
        _ = try await api.save(opened,text:"two")
        do { _ = try await api.save(opened,text:"три"); XCTFail("Stale base was saved") }
        catch let error as CoreError { XCTAssertEqual(error.code,"conflict") }
        // reloading from the original (v1) source opens v2, which then saves
        let reloaded = try await api.openText(.library(entry,LibraryLocation(project:"p")))
        XCTAssertEqual(reloaded.base,v2)
        XCTAssertEqual(reloaded.text,"two")
    }

    func testWorkspaceSaveSendsTheExactPathAndBaseDigest() async throws {
        let api = try api()
        EditorTransport.precondition = true
        EditorTransport.workspace = Data("one".utf8)
        EditorTransport.uploads = []
        let path = #"notes/a"b.txt"#
        let file = try await api.openText(.workspace(chat:chatID,path:path))
        XCTAssertFalse(file.unprotected)
        let saved = try await api.save(file,text:"two")
        XCTAssertEqual(saved.base,TextDocument.digest(Data("two".utf8)))
        XCTAssertEqual(EditorTransport.uploads.last,"baseSha256=\(TextDocument.digest(Data("one".utf8)))&file=notes/a%22b.txt")
        // an agent writes after the read: the server refuses the stale digest
        EditorTransport.workspace = Data("new".utf8)
        do { _ = try await api.save(file,text:"two"); XCTFail("Changed workspace file was overwritten") }
        catch let error as CoreError { XCTAssertEqual(error.code,"conflict") }
        do { _ = try await api.openText(.workspace(chat:chatID,path:"../etc/passwd")); XCTFail("Escaped workspace") } catch is CoreError {}
    }

    func testOlderServerSaveIsUnprotectedAndRefusesNamesThatDoNotRoundTrip() async throws {
        let api = try api()
        EditorTransport.precondition = false
        defer { EditorTransport.precondition = true }
        EditorTransport.workspace = Data("one".utf8)
        let file = try await api.openText(.workspace(chat:chatID,path:"notes/a.txt"))
        XCTAssertTrue(file.unprotected)
        _ = try await api.save(file,text:"two")
        XCTAssertEqual(EditorTransport.uploads.last,"overwrite=1&path=notes")
        EditorTransport.workspace = Data("new".utf8)
        do { _ = try await api.save(file,text:"two"); XCTFail("Changed workspace file was overwritten") }
        catch let error as CoreError { XCTAssertEqual(error.code,"conflict") }
        let quoted = try await api.openText(.workspace(chat:chatID,path:#"notes/a"b.txt"#))
        let count = EditorTransport.uploads.count
        do { _ = try await api.save(quoted,text:"two"); XCTFail("A name that becomes a_b.txt was uploaded") } catch is CoreError {}
        XCTAssertEqual(EditorTransport.uploads.count,count)
    }

    func testNonUTF8FilesAreRefusedInsteadOfRepaired() async throws {
        let api = try api()
        let latin1 = Data([0x63,0x61,0x66,0xe9,0x0a])
        for precondition in [true, false] {
            EditorTransport.precondition = precondition
            EditorTransport.workspace = latin1
            do { _ = try await api.openText(.workspace(chat:chatID,path:"latin1.txt")); XCTFail("Non-UTF-8 opened (precondition \(precondition))") }
            catch let error as CoreError { XCTAssertTrue(error.message.contains("UTF-8")) }
        }
        EditorTransport.precondition = true
        XCTAssertThrowsError(try TextDocument.decode(Data([0x61,0x00])))
        XCTAssertThrowsError(try TextDocument.decode(latin1))
        XCTAssertEqual(try TextDocument.decode(Data([0xef,0xbb,0xbf,0x61])),"\u{feff}a","a BOM is kept, so saving writes it back")
    }
}
