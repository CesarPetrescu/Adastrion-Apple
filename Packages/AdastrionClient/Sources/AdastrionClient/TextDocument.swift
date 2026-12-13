// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A UTF-8 text file opened for editing from a library (personal or project) or an agent chat workspace.
/// Saving fails with status 409 when someone else saved first, so nobody's change is overwritten.
public struct TextDocument {
    public enum Source {
        case library(Record, LibraryLocation)
        case workspace(chat: String, path: String)
    }
    public static let limit = 1_000_000
    public let source: Source
    public let text: String
    /// Library: the version this text came from. Workspace: the sha256 of the bytes this text came from.
    let base: String
    /// A workspace file on a server without the save precondition: a change made just before Save can still be replaced.
    public var unprotected = false

    public var name: String {
        switch source {
        case .library(let entry, _): entry.text("name")
        case .workspace(_, let path): (path as NSString).lastPathComponent
        }
    }

    static func decode(_ data: Data) throws -> String {
        guard data.count <= limit else { throw CoreError("Files up to 1 MB can be edited here.") }
        // strict: a repaired decoding re-encodes to different bytes, so the file is refused instead of corrupted on save
        let text = String(decoding:data,as:UTF8.self)
        guard !data.contains(0), Data(text.utf8) == data else {
            throw CoreError("Only UTF-8 text files can be edited here.")
        }
        return text
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }

    static func conflict() -> CoreError {
        CoreError("This file changed since you opened it. Copy your text, reload and apply it again.",status:409,code:"conflict")
    }
}

public extension CoreAPI {
    func openText(_ source: TextDocument.Source) async throws -> TextDocument {
        switch source {
        case .library(let entry, let place):
            // the newest version, so reloading after a conflict opens the change that caused it
            guard let newest = try await call(place.history(entry).versions,query:place.scope).records("versions")
                .max(by:{ ($0.number("version") ?? 0) < ($1.number("version") ?? 0) }) else { throw CoreError("Reload this file and try again.") }
            let latest = LibraryLocation.entry(entry,at:newest)
            return TextDocument(source:.library(latest,place),text:try TextDocument.decode(try await download(latest,from:place)),base:newest.id)
        case .workspace(let chat, let path):
            let (bytes, protected) = try await workspaceBytes(chat:chat,path:path)
            return TextDocument(source:source,text:try TextDocument.decode(bytes),base:TextDocument.digest(bytes),unprotected:!protected)
        }
    }

    /// Returns the saved document, which is the base for the next save.
    func save(_ document: TextDocument, text: String) async throws -> TextDocument {
        let bytes = Data(text.utf8)
        guard bytes.count <= TextDocument.limit else { throw CoreError("Files up to 1 MB can be edited here.") }
        let file = DraftFile(name:document.name,data:bytes,image:false)
        switch document.source {
        case .library(let entry, let place):
            do {
                let saved = try await replace(entry,with:file,in:place,base:document.base)
                return TextDocument(source:.library(saved,place),text:text,base:saved.text("currentVersionId"))
            } catch let error as CoreError where error.status == 409 { throw TextDocument.conflict() }
        case .workspace(let chat, let path):
            let reply: Record
            if document.unprotected {
                // Older server: the upload names the file by its multipart filename, which drops quotes, backslashes and
                // control characters and is trimmed. Refuse names that would land on another file.
                let name = document.name
                guard name.rangeOfCharacter(from:.controlCharacters.union(CharacterSet(charactersIn:"\"\\"))) == nil,
                      name == name.trimmingCharacters(in:.whitespacesAndNewlines) else {
                    throw CoreError("This server can't save a file named \(name) safely. Rename it or update the server.")
                }
                // ponytail: compare-then-write leaves a short race; only servers with baseSha256 close it.
                guard TextDocument.digest(try await workspaceBytes(chat:chat,path:path).0) == document.base else { throw TextDocument.conflict() }
                reply = try await multipart(file,path:"/api/chats/\(chat)/files/upload",
                                            query:["path":(path as NSString).deletingLastPathComponent,"overwrite":"1"])
            } else {
                do {
                    reply = try await multipart(file,path:"/api/chats/\(chat)/files/upload",query:["file":path,"baseSha256":document.base])
                } catch let error as CoreError where error.code == "file_changed" { throw TextDocument.conflict() }
            }
            let saved = reply.records("files").first
            guard saved?.text("path") == path, saved?.number("size") == bytes.count else { throw CoreError("Save not confirmed. Reload the file to check it.") }
            return TextDocument(source:document.source,text:text,base:TextDocument.digest(bytes),unprotected:document.unprotected)
        }
    }

    /// The file's exact bytes, and whether the server takes `baseSha256` on upload (it reports `sha256` on content reads).
    private func workspaceBytes(chat: String, path: String) async throws -> (Data, Bool) {
        guard UUID(uuidString:chat) != nil, !path.isEmpty, !path.hasPrefix("/"), !path.split(separator:"/").contains("..") else {
            throw CoreError("Choose a file in this workspace.")
        }
        let file = try await call("/api/chats/\(chat)/files/content",query:["path":path])
        guard !file.flag("binary") else { throw CoreError("Only UTF-8 text files can be edited here.") }
        guard !file.flag("truncated"), (file.number("size") ?? 0) <= TextDocument.limit else {
            throw CoreError("Files up to 1 MB can be edited here.")
        }
        let digest = file.text("sha256")
        guard digest.isEmpty else {
            // content is decoded with replacement characters; the digest tells whether it is the file's exact bytes
            let bytes = Data(file.text("content").utf8)
            guard TextDocument.digest(bytes) == digest else { throw CoreError("Only UTF-8 text files can be edited here.") }
            return (bytes, true)
        }
        let raw = try await perform(request("/api/chats/\(chat)/files/raw",query:["path":path])).0
        guard raw.count <= TextDocument.limit else { throw CoreError("Files up to 1 MB can be edited here.") }
        return (raw, false)
    }
}
