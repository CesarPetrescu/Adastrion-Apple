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
    /// Grants turned off and folders being forgotten here, by folder id: they count over `folders` and over Core until a
    /// newer enable here (or the folder's removal) clears them. Saved at once, apart from Core's requests; nil in the
    /// files of earlier builds.
    public var denied: [String: Denial]?

    /// As it counts here: a grant turned off, or a folder being forgotten, here is off whatever was saved for it.
    public var counting: [Folder] { folders.map { $0.counting(denied?[$0.id]) } }

    /// The revision of the folder change that turned each off here (nil: not off here). Only a newer enable clears a
    /// grant's; only the folder's removal (or adding it again, newer) clears a Forget's.
    public struct Denial: Codable, Equatable {
        public var app: Int?, atlas: Int?, forget: Int?
        public init() {}
        public var isEmpty: Bool { app == nil && atlas == nil && forget == nil }
    }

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

        /// This folder as it counts with `d`, what was turned off or forgotten here, applied.
        public func counting(_ d: Denial?) -> Folder {
            guard let d else { return self }
            var f = self
            if d.app != nil || d.forget != nil { f.appControl = false }
            if d.atlas != nil || d.forget != nil { f.atlasDelegation = false }
            return f
        }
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
    /// A sign-in nobody accepted here yet: kept apart from the accepted one, which it replaces only once accepted.
    static var pendingFile: URL { home.appendingPathComponent("host-pending.json") }

    static func directory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// `data` written to a 0600 temporary file, flushed to disk, then renamed over `url` and the rename flushed too
    /// (atomic, durable).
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
        let dir = open(url.deletingLastPathComponent().path, O_RDONLY)
        if dir >= 0 { fsync(dir); close(dir) }
    }

    /// The accepted sign-in.
    public static func load() -> HostState? { read(stateFile, slot: "") }
    /// The sign-in in progress that nobody accepted here (the app or the command quit at the question): to revoke.
    public static func loadPending() -> HostState? { read(pendingFile, slot: "#pending") }

    static func read(_ file: URL, slot: String) -> HostState? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard var state = try? decoder.decode(HostState.self, from: data) else { return nil }
        #if os(macOS)
        // a host.json of an earlier build still holds them; a Keychain item holds them for one sign-in only, and one
        // paired with another sign-in's host.json (an interrupted replacement, a restored backup) is never used
        if let secrets = Keychain.read(slot) {
            guard secrets.server == state.server, secrets.deviceId == state.deviceId else { return nil }
            state.installationKey = secrets.installationKey; state.accessToken = secrets.accessToken; state.refreshToken = secrets.refreshToken
        }
        #endif
        return state
    }

    /// Saves `state` as the accepted sign-in or (`pending`) the one in progress; a signed-out state removes it. Refused
    /// while another process uses this host folder.
    public static func save(_ state: HostState, pending: Bool = false) throws {
        try HomeLock.acquire()
        let file = pending ? pendingFile : stateFile, slot = pending ? "#pending" : ""
        if state.deviceId.isEmpty && state.refreshToken.isEmpty {
            // signed out only once both are gone (one already gone counts)
            #if os(macOS)
            try Keychain.delete(slot)
            #endif
            guard unlink(file.path) == 0 || errno == ENOENT else {
                throw HostError("state_unwritable", "Could not delete \(file.path): \(String(cString: strerror(errno))).")
            }
            return
        }
        var state = state
        #if os(macOS)
        try Keychain.write(.init(server: state.server, deviceId: state.deviceId, installationKey: state.installationKey,
                                 accessToken: state.accessToken, refreshToken: state.refreshToken), slot)
        state.installationKey = Data(); state.accessToken = ""; state.refreshToken = ""
        #endif
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try write(try encoder.encode(state), to: file)
    }

    /// This process's hold on the host folder (see HomeLock): host_busy, with why, while another process has it.
    public static func lock() throws { try HomeLock.acquire() }

    /// The sign-in in progress is gone (accepted, declined or revoked).
    static func clearPending() throws {
        try HomeLock.acquire()
        #if os(macOS)
        try? Keychain.delete("#pending")
        #endif
        try? FileManager.default.removeItem(at: pendingFile)
    }
}

/// One host process per host folder (the app, `adastrion-host run` or a folder command), as the companion keeps one per
/// installation (lock.ts): flock(2) on host.lock, held until the process ends however it ends. A second process
/// refuses to write and says why. Close-on-exec, so Pi and its tools never inherit it.
enum HomeLock {
    private static var held: [String: Int32] = [:]
    private static let guardian = NSLock()

    static func acquire(_ home: URL = HostPaths.home) throws {
        guardian.lock(); defer { guardian.unlock() }
        let dir = try HostPaths.directory(home)
        let path = dir.appendingPathComponent("host.lock").path
        if held[path] != nil { return }
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HostError("state_unwritable", "Could not open \(path).") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw HostError("host_busy", "Another Adastrion host (the Mac app, or adastrion-host run or a folder command) is using \(dir.path). Quit it, then try again.")
        }
        held[path] = fd
    }
}

#if os(macOS)
/// The installation key and tokens as one generic password of the login Keychain, per host home: Pi and the tools it
/// runs read the host's folder (they run as you), but not this item without asking.
enum Keychain {
    /// The sign-in these belong to: a host.json of another server or device never gets them.
    struct Secrets: Codable { var server: String; var deviceId: String; var installationKey: Data; var accessToken: String; var refreshToken: String }

    /// One item per host folder and slot ("" the accepted sign-in, "#pending" the one in progress).
    static func query(_ slot: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Adastrion Host", kSecAttrAccount as String: HostPaths.home.path + slot]
    }

    static func read(_ slot: String) -> Secrets? {
        var q = query(slot)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Secrets.self, from: data)
    }

    static func write(_ secrets: Secrets, _ slot: String) throws {
        let data = try JSONEncoder().encode(secrets)
        var status = SecItemUpdate(query(slot) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(slot)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Adastrion Host sign-in"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw HostError("keychain", "The Keychain refused the sign-in (\(status)).") }
    }

    /// Gone, or already gone.
    static func delete(_ slot: String) throws {
        let status = SecItemDelete(query(slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw HostError("keychain_failed", "Could not delete the sign-in from the Keychain (\(status)).")
        }
    }
}
#endif
