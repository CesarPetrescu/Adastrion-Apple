// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Row: Identifiable {
    var data: [String:Any]
    init(_ data:[String:Any] = [:]) { self.data = data }
    var id:String { text("id") }
    func text(_ key:String) -> String { data[key] as? String ?? "" }
    func number(_ key:String) -> Int { data[key] as? Int ?? 0 }
    func yes(_ key:String) -> Bool { data[key] as? Bool == true }
    func object(_ key:String) -> Row { Row(data[key] as? [String:Any] ?? [:]) }
    func rows(_ key:String) -> [Row] { (data[key] as? [[String:Any]] ?? []).map(Row.init) }
    var standalone: Bool {
        UUID(uuidString:id) != nil && ["execution","agentProfileId","parentChatId","agentTaskId","continuousRunId","workItemId","researchRunId"].allSatisfy { data[$0] == nil || data[$0] is NSNull }
    }
    var content:String {
        let message = object("message")
        guard ["assistant","user"].contains(message.text("role")) else { return "" }
        let plain = message.text("content")
        if !plain.isEmpty { return plain }
        return message.rows("content").filter { $0.text("type") == "text" }.map { $0.text("text") }.joined(separator:"\n")
    }
    var answerable:Bool {
        let state = object("supervision").text("state")
        return !id.isEmpty && (state.isEmpty || state == "user") && ["select","confirm","input"].contains(text("method"))
    }
    /// Small project-only approvals. Anything ambiguous needs the larger review on a phone.
    var projectReview: String? {
        let p = object("package")
        guard text("digest").count == 64, text("digest").allSatisfy(\.isHexDigit),
              ["coordinator","specialist"].contains(text("destination")), data["message"] == nil || data["message"] is NSNull,
              !p.text("objective").isEmpty, p.data["projectPermissions"] == nil || (p.data["projectPermissions"] as? [Any])?.isEmpty == true,
              Set(p.data.keys).isSubset(of:["objective","acceptance","sources","projectPermissions"]),
              p.data["acceptance"] == nil || p.data["acceptance"] is [String],
              p.data["sources"] == nil || p.data["sources"] is [[String:Any]] else { return nil }
        var body = [p.text("objective")]
        for item in p.data["acceptance"] as? [String] ?? [] { body.append("• " + item) }
        for source in p.rows("sources") {
            guard !source.text("excerpt").isEmpty else { return nil }
            let scope = source.text("projectId").isEmpty ? "Personal" : "Project"
            let title = [scope,source.text("title"),source.text("locator"),source.text("type"),source.text("status")]
                .filter { !$0.isEmpty }.joined(separator:" · ")
            body.append(title + "\n" + source.text("excerpt"))
        }
        let text = body.joined(separator:"\n\n")
        return text.utf8.count <= 4000 ? text : nil
    }
    var canReview:Bool {
        !["device_code","existing_chat"].contains(text("destination")) && object("reachTarget").data.isEmpty &&
        object("target").text("chatId").isEmpty && object("target").text("roomId").isEmpty &&
        text("state") == "waiting" && text("reason") == "consent"
    }
}
struct WatchFailure: LocalizedError {
    let description: String
    init(_ description:String) { self.description = description }
    var errorDescription:String? { description }
}
private final class BlockRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}

final class WatchAPI {
    let host:URL
    private let session:URLSession
    private let cookie:String
    var revoked: (() -> Void)?
    init(_ server:String,cookie:String = "",configuration:URLSessionConfiguration = .ephemeral) throws {
        guard let u = URL(string:server), u.scheme == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.path.isEmpty || u.path == "/", u.query == nil, u.fragment == nil,
              cookie.isEmpty || Self.scoped(cookie) else { throw WatchFailure("Check the server or sign in again.") }
        host = u; self.cookie = cookie
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 25
        configuration.urlCache = nil
        session = URLSession(configuration:configuration,delegate:BlockRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }
    static func scoped(_ value:String) -> Bool {
        value.range(of:#"^w\.[A-Za-z0-9_-]{43}$"#,options:.regularExpression) != nil && value.utf8.count == 45
    }
    func request(_ path:String,body:[String:Any]? = nil) throws -> URLRequest {
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("\\"),
              let url = URL(string:path,relativeTo:host)?.absoluteURL, url.host == host.host,
              !cookie.isEmpty || path == "/api/watch/authorize" || path == "/api/watch/token" else { throw WatchFailure("Sign in on this watch.") }
        var req = URLRequest(url:url)
        if !cookie.isEmpty { req.setValue("ac_session="+cookie,forHTTPHeaderField:"Cookie") }
        if let body {
            req.httpMethod = "POST"
            req.httpBody = try JSONSerialization.data(withJSONObject:body)
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        return req
    }
    private func receive(_ req:URLRequest) async throws -> (Row,HTTPURLResponse) {
        let (data,response) = try await session.data(for:req)
        guard let http = response as? HTTPURLResponse else { throw WatchFailure("No response.") }
        let row = Row((try? JSONSerialization.jsonObject(with:data) as? [String:Any]) ?? [:])
        if http.statusCode == 401 { revoked?(); throw WatchFailure("Watch signed out.") }
        guard (200..<300).contains(http.statusCode) else { throw WatchFailure(row.text("message").isEmpty ? "Request failed. Try again." : row.text("message")) }
        return (row,http)
    }
    func call(_ path:String,_ body:[String:Any]? = nil) async throws -> Row {
        try await receive(request(path,body:body)).0
    }
    func redeem(_ code:String) async throws -> String? {
        let (row,response) = try await receive(request("/api/watch/token",body:["deviceCode":code]))
        if row.text("status") == "pending" { return nil }
        guard row.text("status") == "approved",
              let header = response.value(forHTTPHeaderField:"Set-Cookie"),
              let value = HTTPCookie.cookies(withResponseHeaderFields:["Set-Cookie":header],for:host).first(where:{ $0.name == "ac_session" })?.value,
              Self.scoped(value) else { throw WatchFailure("Request denied or expired.") }
        return value
    }
}
