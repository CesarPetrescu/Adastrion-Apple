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
        try run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", file.path, "-C", dir.path])
        return node
    }

    static func installPi(_ dir: URL, node: URL, log: (String) -> Void) throws -> URL {
        let root = dir.appendingPathComponent("pi-\(piVersion)")
        let pi = root.appendingPathComponent("node_modules/@earendil-works/pi-coding-agent")
        if FileManager.default.fileExists(atPath: pi.appendingPathComponent("dist/bundle/rpc-entry.js").path) { return pi }
        log("Installing Pi \(piVersion)…")
        _ = try HostPaths.directory(root)
        for file in ["package.json", "package-lock.json"] {
            guard let source = Bundle.module.url(forResource: "Pi/\(file)", withExtension: nil) else { throw HostError("missing_resource", "\(file) is missing.") }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(file))
            try FileManager.default.copyItem(at: source, to: root.appendingPathComponent(file))
        }
        let bin = node.deletingLastPathComponent()
        try run(bin.appendingPathComponent("npm"), ["ci", "--omit=dev", "--ignore-scripts", "--no-audit", "--no-fund"], cwd: root,
                env: ["PATH": "\(bin.path):/usr/bin:/bin"])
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
/// `{version, sha256, files: [{path, sha256, content}]}`; every file and the bundle hash are checked before use, and a
/// verified bundle is kept under `home`/extension/<sha256> so a later start only compares the hash.
enum PiExtension {
    static func fetch(_ link: CoreLink, home: URL = HostPaths.home) async throws -> URL {
        let r = try await link.device("GET", "/api/code/device/pi-extension")
        return try install(r, home: home)
    }

    static func install(_ r: [String: Any], home: URL) throws -> URL {
        guard let bundle = r["sha256"] as? String, bundle.count == 64, let files = r["files"] as? [[String: Any]], !files.isEmpty else {
            throw HostError("bad_response", "Core sent no Pi extension.")
        }
        let dir = home.appendingPathComponent("extension/\(bundle)")
        let index = dir.appendingPathComponent("index.ts")
        if FileManager.default.fileExists(atPath: index.path) { return index }
        var lines: [String] = []
        var verified: [(String, Data)] = []
        for f in files {
            guard let path = f["path"] as? String, let sum = f["sha256"] as? String, let text = f["content"] as? String,
                  path.range(of: #"^[a-z0-9-]+\.ts$"#, options: .regularExpression) != nil else {
                throw HostError("bad_response", "Core sent a malformed extension file.")
            }
            let data = Data(text.utf8)
            guard sha256Hex(data) == sum else { throw HostError("checksum_mismatch", "\(path) does not match its SHA-256.") }
            verified.append((path, data))
            lines.append("\(path) \(sum)\n")
        }
        guard sha256Hex(Data(lines.sorted().joined().utf8)) == bundle, verified.contains(where: { $0.0 == "index.ts" }) else {
            throw HostError("checksum_mismatch", "The Pi extension does not match its SHA-256.")
        }
        let tmp = try HostPaths.directory(home.appendingPathComponent("extension/.\(bundle)-\(UUID().uuidString)"))
        for (path, data) in verified { try data.write(to: tmp.appendingPathComponent(path)) }
        try? FileManager.default.moveItem(at: tmp, to: dir)
        return index
    }
}
#endif
