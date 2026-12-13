// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HostError: LocalizedError, Equatable {
    public let code: String
    public let message: String
    public var status = 0
    public var errorDescription: String? { message }
    public init(_ code: String, _ message: String, status: Int = 0) { self.code = code; self.message = message; self.status = status }
}

/// A device sign-in in progress (RFC 8628): the person approves `userCode` at `verificationURI` while the host polls.
public struct Grant: Equatable {
    public let deviceCode: String, userCode: String, verificationURI: String, verificationURIComplete: String
    public let expiresAt: Date
    public var interval: TimeInterval
}

/// The host's HTTP side of Core: device sign-in, token rotation and device routes. Owns the persisted state, so a
/// refresh is never run twice at once and a new token pair is saved before it is used.
public actor CoreLink {
    public private(set) var state: HostState
    let origin: URL
    let session: URLSession
    let persist: Bool
    /// A sign-in nobody accepted here yet: saved apart from the accepted one, which it replaces only in `confirm`.
    var pending: Bool
    /// Core's clock minus ours, from the Date header of its responses: signatures carry Core's time.
    var skew: TimeInterval = 0
    var refreshing: Task<String, Error>?

    public init(state: HostState, session: URLSession? = nil, persist: Bool = true) throws {
        guard let url = URL(string: state.server), ["https", "http"].contains(url.scheme ?? ""), url.host != nil else {
            throw HostError("invalid_input", "Enter the server's address, like https://chat.example.com.")
        }
        if url.scheme == "http", !["127.0.0.1", "localhost", "::1"].contains(url.host!) {
            throw HostError("invalid_input", "Use HTTPS for a server that is not on this computer.")
        }
        self.state = state
        origin = url
        self.session = session ?? URLSession(configuration: Self.configuration(), delegate: NoRedirect(), delegateQueue: nil)
        self.persist = persist
        pending = state.confirmedAt == nil
    }

    /// A sign-in left half done (the app or the command quit at the question): signed out on Core, forgotten here.
    /// Only by the process that holds the host folder (host_busy otherwise): another one may be at that question now.
    public static func dropPending() async throws {
        try HostPaths.lock()
        if let p = HostPaths.loadPending(), p.signedIn, let link = try? CoreLink(state: p) { await link.signOut() }
        try? HostPaths.clearPending()
    }

    /// Ephemeral, without cookies, a credential store or a cache, like the app's CoreAPI: a device call carries only its
    /// bearer token and signature. Its session also refuses redirects (NoRedirect).
    public static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        return c
    }

    /// `change` at once, then saved: what must count even when the save fails (an Off, new tokens).
    public func update(_ change: (inout HostState) -> Void) throws {
        change(&state)
        if persist { try HostPaths.save(state, pending: pending) }
    }

    /// `change` kept only once saved: a grant that goes up never counts unsaved.
    public func commit(_ change: (inout HostState) -> Void) throws {
        var next = state
        change(&next)
        if persist { try HostPaths.save(next, pending: pending) }
        state = next
    }

    func url(_ path: String, socket: Bool = false) -> URL {
        var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        parts.path = path
        if socket { parts.scheme = parts.scheme == "https" ? "wss" : "ws" }
        return parts.url!
    }

    /// The signature headers for `path` bound to `bind`, on Core's clock.
    func signed(_ method: String, _ path: String, bind: String) throws -> [String: String] {
        try state.key.headers(method: method, path: path, bind: bind, now: Date().addingTimeInterval(skew))
    }

    func call(_ method: String, _ path: String, body: [String: Any]? = nil, headers: [String: String] = [:]) async throws -> [String: Any] {
        var req = URLRequest(url: url(path))
        req.httpMethod = method
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        let http = response as! HTTPURLResponse
        if let date = http.value(forHTTPHeaderField: "Date"), let core = Self.httpDate.date(from: date) { skew = core.timeIntervalSinceNow }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(http.statusCode) else {
            throw HostError(json["error"] as? String ?? "http_\(http.statusCode)", json["message"] as? String ?? "Core answered \(http.statusCode).", status: http.statusCode)
        }
        return json
    }

    static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    // MARK: sign-in

    /// The platform Core files this device under; ADASTRION_HOST_KIND overrides it (a Linux test run posing as a Mac).
    public static var environmentKind: String {
        if let kind = ProcessInfo.processInfo.environment["ADASTRION_HOST_KIND"], ["macos", "linux"].contains(kind) { return kind }
        #if os(macOS)
        return "macos"
        #else
        return "linux"
        #endif
    }

    /// Starts a sign-in with a fresh installation key and this computer's identity.
    public func authorize(version: String) async throws -> Grant {
        // never a device Core makes for a process that could not keep it (another one holds the host folder)
        if persist { try HostPaths.lock() }
        state = HostState(server: state.server, key: InstallationKey())
        pending = true
        let host = ProcessInfo.processInfo.hostName
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let r = try await call("POST", "/api/code/device/authorize", body: [
            "installationKey": state.key.publicKey, "hostname": String(host.prefix(255)), "os": String(os.prefix(128)),
            "version": version, "environment": ["kind": Self.environmentKind]
        ])
        guard let code = r["device_code"] as? String, let user = r["user_code"] as? String else {
            throw HostError("bad_response", "Core sent an unexpected sign-in answer.")
        }
        return Grant(deviceCode: code, userCode: user, verificationURI: r["verification_uri"] as? String ?? "",
                     verificationURIComplete: r["verification_uri_complete"] as? String ?? "",
                     expiresAt: Date().addingTimeInterval(r["expires_in"] as? Double ?? 600), interval: r["interval"] as? Double ?? 5)
    }

    /// Polls until the person approves (saving the unconfirmed sign-in), denies or the code expires.
    public func redeem(_ grant: Grant) async throws -> HostState.Account {
        var grant = grant
        while Date() < grant.expiresAt {
            try await Task.sleep(nanoseconds: UInt64(grant.interval * 1e9))
            do {
                let path = "/api/code/device/token"
                let r = try await call("POST", path, body: ["grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": grant.deviceCode],
                                       headers: try signed("POST", path, bind: grant.deviceCode))
                let device = r["device"] as? [String: Any] ?? [:], account = r["account"] as? [String: Any] ?? [:]
                do {
                    try take(r)
                    try update {
                        $0.deviceId = device["id"] as? String ?? ""
                        $0.deviceName = device["name"] as? String ?? ""
                        $0.account = .init(id: account["id"] as? String ?? "", email: account["email"] as? String ?? "", name: account["name"] as? String ?? "")
                        $0.confirmedAt = nil
                    }
                } catch {
                    // not staged here: the device Core just made is revoked rather than left behind
                    if let refresh = r["refresh_token"] as? String, let headers = try? signed("POST", "/api/code/device/revoke", bind: refresh) {
                        _ = try? await call("POST", "/api/code/device/revoke", body: ["refresh_token": refresh], headers: headers)
                    }
                    state = HostState(server: state.server)
                    throw error
                }
                return state.account
            } catch let e as HostError where e.code == "authorization_pending" {
            } catch let e as HostError where e.code == "slow_down" {
                grant.interval += 5
            } catch let e as HostError where e.status >= 500 {
                grant.interval = min(grant.interval * 2, 60)
            }
        }
        throw HostError("expired_token", "The sign-in code expired. Start again.")
    }

    func take(_ r: [String: Any]) throws {
        guard let access = r["access_token"] as? String, let refresh = r["refresh_token"] as? String else {
            throw HostError("bad_response", "Core sent no tokens.")
        }
        let expires = Date().addingTimeInterval(r["expires_in"] as? Double ?? 900)
        try update { $0.accessToken = access; $0.refreshToken = refresh; $0.accessExpiresAt = expires }
    }

    /// The person at this computer accepted remote work for the signed-in account, and named the device.
    public func confirm(name: String?) async throws {
        if let name, !name.isEmpty, name != state.deviceName {
            let r = try await call("PATCH", "/api/code/device", body: ["name": name], headers: ["Authorization": "Bearer \(try await access())"])
            let device = r["device"] as? [String: Any]
            try update { $0.deviceName = device?["name"] as? String ?? name }
        }
        // the accepted sign-in now, in place of any earlier one
        var accepted = state
        accepted.confirmedAt = Date()
        if persist { try HostPaths.save(accepted); try HostPaths.clearPending() }
        state = accepted
        pending = false
    }

    /// Signs this device out on Core (signed with what it holds at rest) and forgets it here: whether Core took the
    /// revoke, and why forgetting it here failed (then it is still signed in on the next start).
    @discardableResult
    public func signOut() async -> (revoked: Bool, local: Error?) {
        var revoked = state.refreshToken.isEmpty
        if !revoked, let headers = try? signed("POST", "/api/code/device/revoke", bind: state.refreshToken) {
            revoked = (try? await call("POST", "/api/code/device/revoke", body: ["refresh_token": state.refreshToken], headers: headers)) != nil
        }
        do { try update { $0 = HostState(server: $0.server) } } catch { return (revoked, error) }
        return (revoked, nil)
    }

    // MARK: tokens

    /// A device access token with at least a minute left, rotating the pair when needed.
    public func access(minimum: TimeInterval = 60) async throws -> String {
        if state.accessExpiresAt.timeIntervalSinceNow > minimum { return state.accessToken }
        return try await refresh(stale: state.accessToken)
    }

    /// Rotates the pair unless a rotation already replaced `stale`. Errors carry Core's code (device_revoked stops the host).
    public func refresh(stale: String) async throws -> String {
        if state.accessToken != stale, state.accessExpiresAt.timeIntervalSinceNow > 60 { return state.accessToken }
        if let refreshing { return try await refreshing.value }
        let task = Task { () throws -> String in
            let path = "/api/code/device/refresh"
            let token = state.refreshToken
            let r = try await call("POST", path, body: ["grant_type": "refresh_token", "refresh_token": token],
                                   headers: try signed("POST", path, bind: token))
            try take(r)
            return state.accessToken
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    /// An authenticated device call (Bearer access token), refreshed once on invalid_device_token.
    public func device(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        let token = try await access()
        do { return try await call(method, path, body: body, headers: ["Authorization": "Bearer \(token)"]) }
        catch let e as HostError where e.code == "invalid_device_token" {
            return try await call(method, path, body: body, headers: ["Authorization": "Bearer \(try await refresh(stale: token))"])
        }
    }

    /// The channel's upgrade request: Bearer access token, signed over GET /api/code/connect bound to that token.
    public func channelRequest() async throws -> URLRequest {
        let token = try await access(minimum: 180)
        var req = URLRequest(url: url("/api/code/connect", socket: true))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for (k, v) in try signed("GET", "/api/code/connect", bind: token) { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }
}

/// A device call is answered by Core itself or fails: a redirect (with a refresh token or a model prompt in its body)
/// is never followed.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
