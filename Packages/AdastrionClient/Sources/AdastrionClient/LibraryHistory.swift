// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A library file's versions, the chats that used it, and the reference agents read with files_read.
public extension LibraryLocation {
    func history(_ entry: Record) throws -> (versions: String, uses: String) {
        guard UUID(uuidString:entry.id) != nil, entry.text("kind") == "file" else { throw CoreError("Choose a file.") }
        let root = "/api/library/" + entry.id
        return (root + "/versions", root + "/uses")
    }

    /// The entry as of one version, for `CoreAPI.download` and the editor.
    static func entry(_ entry: Record, at version: Record) -> Record {
        entry.merging(["currentVersionId":version.id,"size":version.fields["size"] ?? -1,"version":version.fields["version"] ?? NSNull()])
    }

    static func reference(_ entry: Record) -> String {
        let quoted = (try? JSONSerialization.data(withJSONObject:entry.text("name"),options:[.fragmentsAllowed,.withoutEscapingSlashes]))
            .flatMap { String(data:$0,encoding:.utf8) } ?? "\"file\""
        return "Library reference: \(quoted) (v\(entry.number("version") ?? 0)), fileId=\(entry.id), versionId=\(entry.text("currentVersionId")). Read with files_read."
    }
}

public extension CoreAPI {
    /// A new version of `entry`, refused with 409 when its current version is no longer `base`.
    func replace(_ entry: Record, with file: DraftFile, in place: LibraryLocation, base: String? = nil) async throws -> Record {
        let expected = base ?? entry.text("currentVersionId")
        guard UUID(uuidString:entry.id) != nil, entry.text("kind") == "file", UUID(uuidString:expected) != nil else {
            throw CoreError("Reload this file and try again.")
        }
        var query = place.scope
        query["targetFileId"] = entry.id
        query["baseVersionId"] = expected
        let saved = try await multipart(file,path:"/api/library/upload",query:query).records("entries").first
        guard let saved, saved.id == entry.id, !saved.text("currentVersionId").isEmpty, saved.text("currentVersionId") != expected else {
            throw CoreError("The new version could not be verified.")
        }
        return saved
    }
}
