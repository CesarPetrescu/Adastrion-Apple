// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Core adds fields as features roll out. Collections and flags default to empty/off.
/// Authentication, control revisions and object identities are checked explicitly.
public struct Record: Identifiable {
    public let fields: [String: Any]
    public init(_ fields: [String: Any] = [:]) { self.fields = fields }
    public init(data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CoreError("Expected an object from the server.")
        }
        self.init(object)
    }
    public var id: String { text("id") }
    public func text(_ key: String, _ fallback: String = "") -> String {
        guard let s = fields[key] as? String, !s.isEmpty else { return fallback }
        return s
    }
    public func flag(_ key: String) -> Bool { fields[key] as? Bool == true }
    public func number(_ key: String) -> Int? { fields[key] as? Int }
    public func strings(_ key: String) -> [String] { fields[key] as? [String] ?? [] }
    public func object(_ key: String) -> Record { Record(fields[key] as? [String: Any] ?? [:]) }
    public func records(_ key: String) -> [Record] { (fields[key] as? [[String: Any]] ?? []).map(Record.init) }
    public func merging(_ values: [String: Any]) -> Record { Record(fields.merging(values) { _, rhs in rhs }) }
    public var title: String { text("title", text("lastMessage", "New chat")) }
    public var execution: Record { object("execution") }
    public var isCode: Bool { execution.text("kind") == "device" }
    public var archived: Bool { !execution.text("archivedAt").isEmpty }
    public var managed: Bool {
        ["agentTaskId", "continuousRunId", "workItemId", "researchRunId"].contains { !text($0).isEmpty }
    }
}

public struct CoreError: LocalizedError {
    public let message: String
    public let status: Int
    public let code: String
    public var errorDescription: String? { message }
    public init(_ message: String, status: Int = 0, code: String = "") {
        self.message = message
        self.status = status
        self.code = code
    }
}

public struct Origin: Equatable {
    public let url: URL

    public init(_ raw: String) throws {
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path) else {
            throw CoreError("Enter the HTTPS address of your Adastrion server without a path.")
        }
        parts.path = ""
        parts.scheme = "https"
        parts.host = host.lowercased()
        guard let url = parts.url else { throw CoreError("Invalid server address.") }
        self.url = url
    }

    public func endpoint(_ path: String, query: [String: String] = [:], socket: Bool = false) throws -> URL {
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("\\"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw CoreError("Invalid API path.")
        }
        if socket { parts.scheme = "wss" }
        parts.path = path
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = parts.url, result.host == url.host else { throw CoreError("Invalid request.") }
        return result
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One immutable origin and cookie per session, including for the socket and image downloads.
public final class CoreAPI {
    public let origin: Origin
    private let session: URLSession
    private let cookie: String
    public init(origin: Origin, cookie: String = "", configuration: URLSessionConfiguration = .ephemeral) {
        self.origin = origin
        self.cookie = cookie
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    public func close() { session.invalidateAndCancel() }
    deinit { close() }

    func request(_ path: String, query: [String: String] = [:], socket: Bool = false) throws -> URLRequest {
        var request = URLRequest(url: try origin.endpoint(path, query: query, socket: socket))
        if !cookie.isEmpty { request.setValue("ac_session=" + cookie, forHTTPHeaderField: "Cookie") }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CoreError("No HTTP response.") }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? Record(data: data)
            throw CoreError(error?.text("message", "Request failed (HTTP \(http.statusCode)).") ??
                            "Request failed (HTTP \(http.statusCode)).", status: http.statusCode,
                            code: error?.text("error") ?? "")
        }
        return (data, http)
    }

    private func json(_ method: String, _ path: String, _ body: [String: Any]?,
                      _ query: [String: String]) async throws -> (Record, HTTPURLResponse) {
        var req = try request(path, query: query)
        req.httpMethod = method
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await perform(req)
        return (data.isEmpty ? Record() : try Record(data: data), response)
    }

    public func call(_ path: String, _ method: String = "GET", _ body: [String: Any]? = nil,
                     query: [String: String] = [:]) async throws -> Record {
        try await json(method, path, body, query).0
    }

    public func login(email: String, password: String) async throws -> (Record, String) {
        try await authenticate("login", ["email": email, "password": password])
    }

    public func register(name: String, email: String, password: String) async throws -> (Record, String) {
        try await authenticate("register", ["email": email, "name": name, "password": password])
    }

    private func authenticate(_ action: String, _ body: [String: String]) async throws -> (Record, String) {
        let (account, http) = try await json("POST", "/api/auth/\(action)", body, [:])
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": http.value(forHTTPHeaderField: "Set-Cookie") ?? ""], for: origin.url)
        guard let token = cookies.first(where: { $0.name == "ac_session" })?.value,
              !token.isEmpty, !account.object("user").id.isEmpty else {
            throw CoreError("The server did not issue a sign-in session.")
        }
        return (account, token)
    }

    /// Use a host-only session cookie in a dedicated, non-persistent web view.
    public func webSession() throws -> HTTPCookie {
        guard !cookie.isEmpty, cookie.utf8.allSatisfy({ (33...126).contains($0) && ![44,59].contains($0) }),
              let value = HTTPCookie.cookies(withResponseHeaderFields: [
                "Set-Cookie":"ac_session=\(cookie); Path=/; Secure; HttpOnly; SameSite=Strict"
              ],for:origin.url).first, value.name == "ac_session", value.value == cookie,
              value.domain.lowercased() == origin.url.host?.lowercased(), value.isSecure, value.isHTTPOnly else {
            throw CoreError("Sign in again to open this page.")
        }
        return value
    }

    public func socket() throws -> URLSessionWebSocketTask {
        let req = try request("/api/ws", query: ["include": "device", "codeWatch": "1"], socket: true)
        let task = session.webSocketTask(with: req)
        task.maximumMessageSize = 32 * 1024 * 1024
        return task
    }

    public func image(_ path: String) async throws -> Data {
        guard path.hasPrefix("/api/chats/"), path.contains("/media/") else { throw CoreError("Invalid media.") }
        return try await perform(request(path)).0
    }

    public func upload(_ file: DraftFile, to chat: String) async throws -> String {
        let response = try await multipart(file, path:"/api/chats/\(chat)/uploads", query:[:])
        guard let name = response.records("files").first?.text("name"), !name.isEmpty else {
            throw CoreError("Upload could not be verified.")
        }
        return name
    }

    private func multipart(_ file: DraftFile, path: String, query: [String:String]) async throws -> Record {
        var req = try request(path, query: query)
        let boundary = UUID().uuidString
        let name = file.name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"/\\"))).joined(separator: "_")
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        data.append(file.data)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = data
        let (result, _) = try await perform(req)
        return try Record(data:result)
    }

    public func upload(_ file: DraftFile, toLibrary place: LibraryLocation) async throws -> Record {
        let response = try await multipart(file, path:"/api/library/upload", query:place.folderQuery())
        guard let entry = response.records("entries").first, !entry.id.isEmpty else {
            throw CoreError("File upload could not be verified.")
        }
        return entry
    }

    public func stage(_ file: DraftFile, in room: String) async throws -> Record {
        guard UUID(uuidString:room) != nil else { throw CoreError("Select a group conversation.") }
        let result = try await multipart(file,path:"/api/rooms/\(room)/files",query:[:])
        guard let item = result.records("files").first, item.text("roomId") == room, item.text("state") == "staged" else {
            throw CoreError("Attachment was not confirmed.")
        }
        return item
    }

    public func downloadGroupFile(_ item: Record, in room: String) async throws -> Data {
        guard UUID(uuidString:item.id) != nil, item.text("roomId") == room, item.text("state") == "ready",
              let size = item.number("size"), size >= 0, size <= 32*1024*1024 else {
            throw CoreError("Select an available file up to 32 MB.")
        }
        let bytes = try await perform(request("/api/room-files/\(item.id)",query:["download":"1"])).0
        guard bytes.count == size else { throw CoreError("The attachment size changed.") }
        return bytes
    }

    public func workspaceUpload(_ file: DraftFile, chat: String, path: String) async throws {
        guard UUID(uuidString:chat) != nil else { throw CoreError("Select an available workspace.") }
        let reply = try await multipart(file,path:"/api/chats/\(chat)/files/upload",query:["path":path])
        guard reply.records("files").first?.number("size") == file.data.count else { throw CoreError("Upload not confirmed.") }
    }

    public func exportTransfer(_ item: Record, chat: String) async throws -> Data {
        guard UUID(uuidString:item.id) != nil, item.text("state") == "completed", item.text("sourceChatId") == chat,
              item.text("destinationChatId").isEmpty, let size = item.number("size"), size >= 0, size <= 32*1024*1024 else {
            throw CoreError("Choose a completed export up to 32 MB.")
        }
        let data = try await perform(request("/api/file-transfers/\(item.id)/download")).0
        guard data.count == size else { throw CoreError("File size does not match the snapshot.") }
        return data
    }

    public func download(_ entry: Record, from place: LibraryLocation) async throws -> Data {
        guard UUID(uuidString:entry.id) != nil, entry.text("kind") == "file",
              let size = entry.number("size"), size >= 0, size <= 32 * 1024 * 1024,
              UUID(uuidString:entry.text("currentVersionId")) != nil else {
            throw CoreError("Choose a file up to 32 MB to export from this view.")
        }
        var query = place.scope
        query["versionId"] = entry.text("currentVersionId")
        let bytes = try await perform(request("/api/library/\(entry.id)/download", query:query)).0
        guard bytes.count == size else { throw CoreError("The download size changed. Reload this folder.") }
        return bytes
    }
}
