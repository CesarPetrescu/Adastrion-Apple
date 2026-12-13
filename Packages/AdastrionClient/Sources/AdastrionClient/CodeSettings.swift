// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The owner's computers (/code/devices): rename, stop everything, or sign one out.
public enum DeviceAction {
    case rename(String), stopAll, remove

    public func change(for device: Record) throws -> Change {
        guard UUID(uuidString: device.id) != nil else { throw CoreError("Computer unavailable.") }
        let root = "/api/code/devices/" + device.id
        switch self {
        case .rename(let name):
            let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 100 else { throw CoreError("Enter a name up to 100 characters.") }
            return Change(root, "PATCH", ["name": text])
        case .stopAll: return Change(root + "/stop-all", "POST", [:])
        case .remove: return Change(root, "DELETE")
        }
    }
}

/// A folder's remote switches and project choices (/code/permissions). App control and Atlas are only turned on at the
/// computer, so a remote change can only turn them off.
public enum FolderAction {
    case turnOffAppControl, turnOffAtlas, project(Record, policy: String)

    public func change(for folder: Record) throws -> Change {
        guard UUID(uuidString: folder.id) != nil else { throw CoreError("Folder unavailable.") }
        let root = "/api/code/workspaces/" + folder.id
        switch self {
        case .turnOffAppControl:
            guard folder.flag("appControl") else { throw CoreError("App control is already off.") }
            return Change(root, "PATCH", ["appControl": false])
        case .turnOffAtlas:
            guard folder.flag("atlasDelegation") else { throw CoreError("Atlas is already off here.") }
            return Change(root, "PATCH", ["atlasDelegation": false])
        case .project(let row, let policy):
            guard UUID(uuidString: row.text("projectId")) != nil, ["allow", "ask", "deny"].contains(policy) else { throw CoreError("Choose a project and a choice.") }
            return Change(root + "/projects/" + row.text("projectId"), "PUT", ["policy": policy, "expectedRevision": row.number("revision") ?? 0])
        }
    }
}
