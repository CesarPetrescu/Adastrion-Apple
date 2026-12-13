// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where Pi comes from. Node and Pi are open source: Node is a pinned nodejs.org release checked against its SHA-256,
/// Pi is installed by that Node's npm from the lockfile bundled here (npm checks every package's sha512). The Adastrion
/// Pi extension is Core's private code: Core serves it to signed-in devices and the host checks its SHA-256.
public struct PiRuntime {
    public let node: URL
    /// `@earendil-works/pi-coding-agent`'s package root.
    public let pi: URL
    public var entry: URL { pi.appendingPathComponent("dist/bundle/rpc-entry.js") }

    public static let nodeVersion = "v24.21.0"
    public static let piVersion = "1.0.0"
    /// SHA-256 of nodejs.org/dist/v24.21.0/node-v24.21.0-<platform>.tar.gz (from its SHASUMS256.txt).
    static let nodeSHA256 = [
        "darwin-arm64": "bed7eea5325e1108f32ce5228ddd6a5f0f08a499ee42aa7442aea583702f6057",
        "darwin-x64": "1462cb3b3046b815cf8ea436d3da450ec1a9f11dac7e5a46b0ada5305d7e8097",
        "linux-x64": "6e1db87ef58b8819e5d5402eff1536491b18edd8eb7bee5ef7897876e88dc5ff",
        "linux-arm64": "724282c3b43aec998aa9527380465b45d229e021b58035f5f4f63095eabfe5d5",
    ]

    static var platform: String {
        #if os(macOS)
        let os = "darwin"
        #else
        let os = "linux"
        #endif
        #if arch(arm64)
        return "\(os)-arm64"
        #else
        return "\(os)-x64"
        #endif
    }

    /// The runtime, installed on first use under `home`/runtime. ADASTRION_NODE and ADASTRION_PI_ROOT point at an
    /// existing Node and Pi instead (development and tests).
    public static func ensure(home: URL = HostPaths.home, log: (String) -> Void = { _ in }) async throws -> PiRuntime {
        let env = ProcessInfo.processInfo.environment
        let dir = try HostPaths.directory(home.appendingPathComponent("runtime"))
        let node: URL
        if let custom = env["ADASTRION_NODE"], !custom.isEmpty { node = URL(fileURLWithPath: custom) }
        else { node = try await installNode(dir, log: log) }
        let pi: URL
        if let custom = env["ADASTRION_PI_ROOT"], !custom.isEmpty { pi = URL(fileURLWithPath: custom) }
        else { pi = try installPi(dir, node: node, log: log) }
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: pi.appendingPathComponent("package.json"))) as? [String: Any]
        guard manifest?["version"] as? String == piVersion else {
            throw HostError("pi_version", "Pi \(piVersion) is required; \(pi.path) has \(manifest?["version"] ?? "none").")
        }
        return PiRuntime(node: node, pi: pi)
    }

    static func installNode(_ dir: URL, log: (String) -> Void) async throws -> URL {
        let name = "node-\(nodeVersion)-\(platform)"
        let node = dir.appendingPathComponent("\(name)/bin/node")
        if FileManager.default.isExecutableFile(atPath: node.path) { return node }
        guard let expected = nodeSHA256[platform] else { throw HostError("unsupported", "No Node build for \(platform).") }
        log("Downloading Node \(nodeVersion)…")
        let (file, response) = try await URLSession.shared.download(from: URL(string: "https://nodejs.org/dist/\(nodeVersion)/\(name).tar.gz")!)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HostError("download_failed", "Node could not be downloaded.") }
        guard sha256Hex(try Data(contentsOf: file, options: .mappedIfSafe)) == expected else {
            throw HostError("checksum_mismatch", "The Node download does not match its pinned SHA-256.")
        }
        let stage = try HostPaths.directory(dir.appendingPathComponent(".stage-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: stage) }
        try run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", file.path, "-C", stage.path])
        try publish(stage.appendingPathComponent(name), as: dir.appendingPathComponent(name), entry: node)
        return node
    }

    /// Moves a complete install from its private staging folder into place in one rename, so an interrupted install
    /// never looks finished. One another process put there first is kept; one without its `entry` (an earlier build's
    /// interrupted install) is replaced.
    /// ponytail: a staging folder an interrupted install left stays until removed by hand; sweep `.stage-*` if they pile up.
    static func publish(_ staged: URL, as final: URL, entry: URL) throws {
        if rename(staged.path, final.path) == 0 || FileManager.default.fileExists(atPath: entry.path) { return }
        try? FileManager.default.removeItem(at: final)
        guard rename(staged.path, final.path) == 0 else { throw HostError("install_failed", "Could not move the install into \(final.path).") }
    }

    static func installPi(_ dir: URL, node: URL, log: (String) -> Void) throws -> URL {
        let root = dir.appendingPathComponent("pi-\(piVersion)")
        let pi = root.appendingPathComponent("node_modules/@earendil-works/pi-coding-agent")
        if FileManager.default.fileExists(atPath: pi.appendingPathComponent("dist/bundle/rpc-entry.js").path) { return pi }
        log("Installing Pi \(piVersion)…")
        let stage = try HostPaths.directory(dir.appendingPathComponent(".stage-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: stage) }
        for file in ["package.json", "package-lock.json"] {
            guard let source = Bundle.module.url(forResource: "Pi/\(file)", withExtension: nil) else { throw HostError("missing_resource", "\(file) is missing.") }
            try FileManager.default.copyItem(at: source, to: stage.appendingPathComponent(file))
        }
        let bin = node.deletingLastPathComponent()
        try run(bin.appendingPathComponent("npm"), ["ci", "--omit=dev", "--ignore-scripts", "--no-audit", "--no-fund"], cwd: stage,
                env: ["PATH": "\(bin.path):/usr/bin:/bin"])
        try publish(stage, as: root, entry: pi.appendingPathComponent("dist/bundle/rpc-entry.js"))
        return pi
    }

    static func run(_ tool: URL, _ args: [String], cwd: URL? = nil, env: [String: String]? = nil) throws {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 } }
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw HostError("install_failed", "\(tool.lastPathComponent) \(args.first ?? "") failed (\(p.terminationStatus)).") }
    }
}

/// The Adastrion Pi extension as Core serves it to this device: GET /api/code/device/pi-extension returns
/// `{version, sha256, files: [{path, sha256, content}]}`. Every file and the bundle hash are checked before use, and a
/// verified bundle is kept under `home`/extension/<sha256> with its SHA256SUMS; every launch checks it again (a real
/// folder directly in the cache, regular files only, every hash) before Pi loads it.
enum PiExtension {
    static func fetch(_ link: CoreLink, home: URL = HostPaths.home) async throws -> URL {
        let r = try await link.device("GET", "/api/code/device/pi-extension")
        return try install(r, home: home)
    }

    static let name = #"^[a-z0-9-]+\.ts$"#
    /// One publication at a time (other processes are kept out by the home lock): a copy another start just put in place
    /// and checked is used, never replaced under a Pi loading it.
    /// ponytail: one lock for every digest; a lock per digest if two bundles ever install at once.
    static let publishing = NSLock()

    static func install(_ r: [String: Any], home: URL) throws -> URL {
        publishing.lock(); defer { publishing.unlock() }
        guard let bundle = r["sha256"] as? String, bundle.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let files = r["files"] as? [[String: Any]], !files.isEmpty else {
            throw HostError("bad_response", "Core sent no Pi extension.")
        }
        let root = try HostPaths.directory(home.appendingPathComponent("extension"))
        let dir = root.appendingPathComponent(bundle)
        if let index = cached(dir, bundle: bundle) { return index }
        var lines: [String] = []
        var verified: [(String, Data)] = []
        for f in files {
            guard let path = f["path"] as? String, let sum = f["sha256"] as? String, let text = f["content"] as? String,
                  path.range(of: name, options: .regularExpression) != nil else {
                throw HostError("bad_response", "Core sent a malformed extension file.")
            }
            let data = Data(text.utf8)
            guard sha256Hex(data) == sum else { throw HostError("checksum_mismatch", "\(path) does not match its SHA-256.") }
            verified.append((path, data))
            lines.append("\(path) \(sum)\n")
        }
        let manifest = Data(lines.sorted().joined().utf8)
        guard sha256Hex(manifest) == bundle, verified.contains(where: { $0.0 == "index.ts" }) else {
            throw HostError("checksum_mismatch", "The Pi extension does not match its SHA-256.")
        }
        let tmp = try HostPaths.directory(root.appendingPathComponent(".\(bundle)-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: tmp) }
        for (path, data) in verified { try data.write(to: tmp.appendingPathComponent(path)) }
        try manifest.write(to: tmp.appendingPathComponent("SHA256SUMS"))
        // a cached copy that failed its check (changed, or a link) is replaced
        if (try? FileManager.default.attributesOfItem(atPath: dir.path)) != nil { try FileManager.default.removeItem(at: dir) }
        _ = rename(tmp.path, dir.path) // another process may have put it there first: either way it is checked now
        guard let index = cached(dir, bundle: bundle) else { throw HostError("install_failed", "Could not keep the Pi extension in \(dir.path).") }
        return index
    }

    /// index.ts of the bundle kept at `dir`, if it still checks out: a folder (not a link) right in the cache, a
    /// SHA256SUMS whose own hash is the bundle's, and every file it lists a regular file with that hash.
    static func cached(_ dir: URL, bundle: String) -> URL? {
        func regular(_ url: URL) -> Data? {
            guard (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
            return try? Data(contentsOf: url)
        }
        guard (try? FileManager.default.attributesOfItem(atPath: dir.path))?[.type] as? FileAttributeType == .typeDirectory,
              let root = Folders.realPath(dir.deletingLastPathComponent().path), Folders.realPath(dir.path) == root + "/" + bundle,
              let manifest = regular(dir.appendingPathComponent("SHA256SUMS")), sha256Hex(manifest) == bundle else { return nil }
        var index = false
        for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 2, parts[0].range(of: name, options: .regularExpression) != nil,
                  let data = regular(dir.appendingPathComponent(parts[0])), sha256Hex(data) == parts[1] else { return nil }
            if parts[0] == "index.ts" { index = true }
        }
        return index ? dir.appendingPathComponent("index.ts") : nil
    }
}
#endif
