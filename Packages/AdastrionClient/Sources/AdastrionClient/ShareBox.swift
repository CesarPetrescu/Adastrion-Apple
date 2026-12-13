// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Something another app shared with Adastrion, waiting to become a composer draft. Nothing is sent.
public struct SharedDrop: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var created = Date()
    /// Shared text and links, one per line.
    public var text: String
    /// Paths inside the drop's folder, `<n>/<name>`.
    public var files: [String]
    /// An existing chat, or nil for a new chat (in `project` when set).
    public var chat: String?
    public var project: String?
    public init(text: String = "", files: [String] = [], chat: String? = nil, project: String? = nil) {
        self.text = text
        self.files = files
        self.chat = chat
        self.project = project
    }
}

/// A recent chat, or a project for a new chat, that the share sheet offers. The app writes these.
public struct ShareTarget: Codable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let project: Bool
    public init(id: String, title: String, project: Bool) {
        self.id = id
        self.title = title
        self.project = project
    }
}

/// One folder per drop under `root`. A drop counts once its `drop.json` exists, so a cancelled or
/// interrupted share never imports half its files.
public struct ShareBox {
    public let root: URL
    public init(root: URL) { self.root = root }

    /// App Groups to try, first match wins: those a signer names in Info.plist (`ALTAppGroups`, set by
    /// AltStore and SideStore), then `group.<main app bundle ID>`, which iloader registers for the
    /// bundle ID it rewrites while signing. The share extension's ID is the app's plus `.share`.
    public static func groups(bundleID: String, info: [String: Any]) -> [String] {
        let main = bundleID.hasSuffix(".share") ? String(bundleID.dropLast(6)) : bundleID
        let ids = (info["ALTAppGroups"] as? [String] ?? []) + ["group." + main]
        return ids.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func folder(_ drop: SharedDrop) -> URL { root.appendingPathComponent(drop.id.uuidString, isDirectory: true) }

    /// Where the drop's next file goes: `<n>/<name>` with only the last path component of `name`.
    public func slot(for drop: SharedDrop, named name: String) throws -> (path: String, url: URL) {
        var clean = URL(fileURLWithPath: name).lastPathComponent
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty || clean == "/" { clean = "Shared file" }
        let path = "\(drop.files.count)/\(clean)"
        let url = folder(drop).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (path, url)
    }

    public func add(_ data: Data, named name: String, to drop: inout SharedDrop) throws {
        let slot = try slot(for: drop, named: name)
        try data.write(to: slot.url)
        drop.files.append(slot.path)
    }

    public func add(_ file: URL, named name: String, to drop: inout SharedDrop) throws {
        let slot = try slot(for: drop, named: name)
        try FileManager.default.copyItem(at: file, to: slot.url)
        drop.files.append(slot.path)
    }

    /// Marks the drop complete; the app imports it on its next activation.
    public func finish(_ drop: SharedDrop) throws {
        try FileManager.default.createDirectory(at: folder(drop), withIntermediateDirectories: true)
        try JSONEncoder().encode(drop).write(to: folder(drop).appendingPathComponent("drop.json"), options: .atomic)
    }

    /// Complete drops, oldest first.
    public func pending() -> [SharedDrop] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { name -> SharedDrop? in
            let file = root.appendingPathComponent(name).appendingPathComponent("drop.json")
            guard let data = try? Data(contentsOf: file), let drop = try? JSONDecoder().decode(SharedDrop.self, from: data),
                  drop.id.uuidString == name else { return nil }
            return drop
        }.sorted { $0.created < $1.created }
    }

    /// A file of a complete drop; nil for a path that leaves its folder.
    public func url(_ path: String, in drop: SharedDrop) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Int(parts[0]) != nil, !parts[1].isEmpty, !parts[1].hasPrefix(".") else { return nil }
        return folder(drop).appendingPathComponent(path)
    }

    public func remove(_ drop: SharedDrop) { try? FileManager.default.removeItem(at: folder(drop)) }

    /// Sign-out: drops and the recent chat list both go.
    public func removeAll() { try? FileManager.default.removeItem(at: root) }

    public var targets: [ShareTarget] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("targets.json")) else { return [] }
        return (try? JSONDecoder().decode([ShareTarget].self, from: data)) ?? []
    }

    public func save(targets: [ShareTarget]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(targets).write(to: root.appendingPathComponent("targets.json"), options: .atomic)
    }
}
