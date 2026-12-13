// SPDX-License-Identifier: GPL-3.0-only
import Foundation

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
    /// Library: the version this text came from. Workspace: the text itself (the workspace has no revisions).
    let base: String

    public var name: String {
        switch source {
        case .library(let entry, _): entry.text("name")
        case .workspace(_, let path): (path as NSString).lastPathComponent
        }
    }

    static func decode(_ data: Data) throws -> String {
        guard data.count <= limit else { throw CoreError("Files up to 1 MB can be edited here.") }
        guard !data.contains(0), let text = String(data:data,encoding:.utf8) else {
            throw CoreError("Only UTF-8 text files can be edited here.")
        }
        return text
    }

    static func conflict() -> CoreError {
        CoreError("This file changed since you opened it. Copy your text, reload and apply it again.",status:409,code:"conflict")
    }
}

public extension CoreAPI {
    func openText(_ source: TextDocument.Source) async throws -> TextDocument {
        switch source {
        case .library(let entry, let place):
            let text = try TextDocument.decode(try await download(entry,from:place))
            return TextDocument(source:source,text:text,base:entry.text("currentVersionId"))
        case .workspace(let chat, let path):
            return TextDocument(source:source,text:try await workspaceText(chat:chat,path:path),base:"")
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
            // ponytail: compare-then-write leaves a short race; Core has no workspace file revision to send.
            guard try await workspaceText(chat:chat,path:path) == document.text else { throw TextDocument.conflict() }
            let folder = (path as NSString).deletingLastPathComponent
            let reply = try await multipart(file,path:"/api/chats/\(chat)/files/upload",query:["path":folder,"overwrite":"1"])
            guard reply.records("files").first?.number("size") == bytes.count else { throw CoreError("Save not confirmed.") }
            return TextDocument(source:document.source,text:text,base:"")
        }
    }

    private func workspaceText(chat: String, path: String) async throws -> String {
        guard UUID(uuidString:chat) != nil, !path.isEmpty, !path.hasPrefix("/"), !path.split(separator:"/").contains("..") else {
            throw CoreError("Choose a file in this workspace.")
        }
        let file = try await call("/api/chats/\(chat)/files/content",query:["path":path])
        guard !file.flag("binary") else { throw CoreError("Only UTF-8 text files can be edited here.") }
        guard !file.flag("truncated"), (file.number("size") ?? 0) <= TextDocument.limit else {
            throw CoreError("Files up to 1 MB can be edited here.")
        }
        return file.text("content")
    }
}
