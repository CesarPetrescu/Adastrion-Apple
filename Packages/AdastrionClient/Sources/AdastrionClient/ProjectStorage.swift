// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A project's shared storage folder: plain files members upload and agents read.
public extension CoreAPI {
    func uploadToStorage(_ file: DraftFile, project: String) async throws {
        guard UUID(uuidString:project) != nil else { throw CoreError("Project unavailable.") }
        let reply = try await multipart(file,path:"/api/projects/\(project)/storage",query:[:])
        guard reply.records("files").first?.number("size") == file.data.count else { throw CoreError("Upload not confirmed.") }
    }

    func storageFile(project: String, name: String, size: Int) async throws -> Data {
        guard UUID(uuidString:project) != nil, !name.isEmpty, !name.contains("/"), name != "..", (0...32*1024*1024).contains(size) else {
            throw CoreError("Choose a file up to 32 MB.")
        }
        let bytes = try await perform(request("/api/projects/\(project)/storage/file",query:["name":name])).0
        guard bytes.count == size else { throw CoreError("The file changed. Reload storage.") }
        return bytes
    }
}
