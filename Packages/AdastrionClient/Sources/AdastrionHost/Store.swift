// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What the host keeps between launches: its sign-in, installation key and registered folders, in one 0600 JSON file.
/// ponytail: a file like the Linux companion's credentials.json; move the tokens and key to the Keychain on macOS.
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
        public init(id: String, path: String, name: String) { self.id = id; self.path = path; self.name = name }
    }
    public init(server: String, key: InstallationKey = InstallationKey()) { self.server = server; installationKey = key.raw }
    public var signedIn: Bool { !deviceId.isEmpty && !refreshToken.isEmpty }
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

    public static func load() -> HostState? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(HostState.self, from: data)
    }

    public static func save(_ state: HostState?) throws {
        guard let state else { try? FileManager.default.removeItem(at: stateFile); return }
        _ = try directory(home)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let tmp = home.appendingPathComponent("host.json.tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: try encoder.encode(state), attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, stateFile.path) == 0 // atomic, and unlike replaceItemAt fine on Linux when host.json is new
        else { throw HostError("state_unwritable", "Could not save \(stateFile.path).") }
    }
}
