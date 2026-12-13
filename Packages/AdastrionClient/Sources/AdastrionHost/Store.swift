// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if os(macOS)
import Security
#endif

/// What the host keeps between launches: its sign-in, installation key and registered folders. On macOS the key and
/// tokens are in the Keychain and host.json holds the rest; on Linux everything is in host.json (0600), like the
/// companion's credentials.json.
public struct HostState: Codable, Equatable {
    public var server: String
    public var installationKey: Data
    public var deviceId = ""
    public var deviceName = ""
    public var account = Account()
    public var accessToken = ""
    public var accessExpiresAt = Date.distantPast
    public var refreshToken = ""
    /// Set once the person at this computer accepted remote work for `account` (the companion's local confirmation).
    public var confirmedAt: Date?
    public var folders: [Folder] = []

    public struct Account: Codable, Equatable { public var id = "", email = "", name = "" }
    public struct Folder: Codable, Equatable, Identifiable {
        /// Core's registration id (code_workspaces.id).
        public var id: String
        public var path: String
        public var name: String
        public var appControl = false
        public var atlasDelegation = false
        /// macOS security-scoped bookmark of the folder the person picked.
        public var bookmark: Data?
        /// The folder's identity (dev:ino) when it was registered: a folder at `path` with another one is not this one.
        public var canonicalId: String?
        public init(id: String, path: String, name: String) { self.id = id; self.path = path; self.name = name }
    }
    public init(server: String, key: InstallationKey = InstallationKey()) { self.server = server; installationKey = key.raw }
    public var signedIn: Bool { !deviceId.isEmpty && !refreshToken.isEmpty }
    /// Signed in, and accepted by the person at this computer: only then does the host register, grant or connect.
    public var accepted: Bool { signedIn && confirmedAt != nil }
    public var key: InstallationKey { (try? InstallationKey(raw: installationKey)) ?? InstallationKey() }
}

public enum HostPaths {
    /// ADASTRION_HOST_HOME, else ~/Library/Application Support/Adastrion Host on macOS and $XDG_STATE_HOME/adastrion-host on Linux.
    public static var home: URL {
        let env = ProcessInfo.processInfo.environment
        if let custom = env["ADASTRION_HOST_HOME"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        #if os(Linux)
        let base = env["XDG_STATE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        return base.appendingPathComponent("adastrion-host")
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Adastrion Host")
        #endif
    }
    static var stateFile: URL { home.appendingPathComponent("host.json") }

    static func directory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// `data` written to a 0600 temporary file, flushed to disk, then renamed over `url` (atomic, durable).
    static func write(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: tmp.path) else { throw HostError("state_unwritable", "Could not write \(url.path).") }
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch { try? handle.close(); throw HostError("state_unwritable", "Could not write \(url.path): \(error.localizedDescription)") }
        guard rename(tmp.path, url.path) == 0 else { throw HostError("state_unwritable", "Could not save \(url.path).") }
    }

    public static func load() -> HostState? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard var state = try? decoder.decode(HostState.self, from: data) else { return nil }
        #if os(macOS)
        // a host.json of an earlier build still holds them: kept until the next save moves them to the Keychain
        if let secrets = Keychain.read() { state.installationKey = secrets.installationKey; state.accessToken = secrets.accessToken; state.refreshToken = secrets.refreshToken }
        #endif
        return state
    }

    public static func save(_ state: HostState?) throws {
        guard var state else {
            #if os(macOS)
            Keychain.delete()
            #endif
            try? FileManager.default.removeItem(at: stateFile)
            return
        }
        _ = try directory(home)
        #if os(macOS)
        try Keychain.write(.init(installationKey: state.installationKey, accessToken: state.accessToken, refreshToken: state.refreshToken))
        state.installationKey = Data(); state.accessToken = ""; state.refreshToken = ""
        #endif
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try write(try encoder.encode(state), to: stateFile)
    }
}

#if os(macOS)
/// The installation key and tokens as one generic password of the login Keychain, per host home: Pi and the tools it
/// runs read the host's folder (they run as you), but not this item without asking.
enum Keychain {
    struct Secrets: Codable { var installationKey: Data; var accessToken: String; var refreshToken: String }

    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Adastrion Host", kSecAttrAccount as String: HostPaths.home.path]
    }

    static func read() -> Secrets? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Secrets.self, from: data)
    }

    static func write(_ secrets: Secrets) throws {
        let data = try JSONEncoder().encode(secrets)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Adastrion Host sign-in"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw HostError("keychain", "The Keychain refused the sign-in (\(status)).") }
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
#endif
