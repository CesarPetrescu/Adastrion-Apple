// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation

public struct ProjectAccess: Identifiable {
    public enum Policy: String, CaseIterable { case ask, allow, deny }
    public let id, name: String
    public let policy: Policy
    let revision: Int
    fileprivate let owner: UUID
    fileprivate let folder: HostState.Folder
}

extension CodeHost {
    private func projectEndpoint(_ f: HostState.Folder, granting: Bool) throws -> String {
        try queue.sync {
            guard Wire.validId(f.id), !closing, let current = folder(f.id), current.path == f.path,
                  current.canonicalId == f.canonicalId, current.canonicalId != nil else {
                throw HostError("bad_request","The account or folder changed. Reload permissions first.")
            }
            if granting { try Folders.verify(f.path, id: f.canonicalId) }
            return "/api/code/device/workspaces/" + f.id + "/projects"
        }
    }

    private func decodeProjects(_ result: Frame, folder: HostState.Folder) throws -> [ProjectAccess] {
        let invalid = HostError("bad_response","The server returned incomplete project permissions.")
        guard let rows = result["projects"] as? [Frame] else { throw invalid }
        return try rows.map { row in
            guard let id = row["projectId"] as? String, UUID(uuidString:id) != nil,
                  let name = row["name"] as? String, let revision = row["revision"] as? Int, revision >= 0,
                  let policy = ProjectAccess.Policy(rawValue:row["policy"] as? String ?? "") else { throw invalid }
            return ProjectAccess(id:id,name:name,policy:policy,revision:revision,owner:permissionScope,folder:folder)
        }
    }

    public func projects(_ f: HostState.Folder) async throws -> [ProjectAccess] {
        let path = try projectEndpoint(f,granting:false)
        return try decodeProjects(await link.device("GET",path),folder:f)
    }

    public func setProject(_ project: ProjectAccess, policy: ProjectAccess.Policy) async throws -> [ProjectAccess] {
        guard project.owner == permissionScope else { throw HostError("forbidden","Reload after changing accounts.") }
        let path = try projectEndpoint(project.folder,granting:policy == .allow)
        let result = try await link.device("PUT",path + "/" + project.id,
                                          body:["policy":policy.rawValue,"expectedRevision":project.revision])
        return try decodeProjects(result,folder:project.folder)
    }
}
#endif
