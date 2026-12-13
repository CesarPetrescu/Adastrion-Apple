// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct LibraryLocation: Hashable {
    public let project: String?
    public let parent: String?
    public let trash: Bool
    public init(project: String? = nil, parent: String? = nil, trash: Bool = false) {
        self.project = project
        self.parent = parent
        self.trash = trash
    }
    public var scope: [String:String] { project.map { ["projectId":$0] } ?? [:] }

    public func folderQuery() throws -> [String:String] {
        guard !trash else { throw CoreError("Choose a destination outside the trash.") }
        var query = scope
        query["parentId"] = parent
        return query
    }

    public func listQuery(search: String) throws -> [String:String] {
        if trash { return scope.merging(["trash":"true"]) { _, rhs in rhs } }
        if search.isEmpty { return try folderQuery() }
        return scope.merging(["query":search]) { _, rhs in rhs }
    }

    public func newFolder(_ name: String) throws -> Change {
        _ = try folderQuery()
        var body = ["name":try validated(name)]
        body["parentId"] = parent
        return Change("/api/library/folders","POST",body,query:scope)
    }
    private func validated(_ name: String) throws -> String {
        let label = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 255, label != ".", label != "..", !label.contains("/"), !label.contains("\\")
        else { throw CoreError("Enter a single file or folder name.") }
        return label
    }

    public func change(_ entry: Record, name: String? = nil) throws -> Change {
        guard UUID(uuidString:entry.id) != nil, !entry.text("name").isEmpty,
              trash == !entry.text("deletedAt").isEmpty else { throw CoreError("Refresh this folder and try again.") }
        let from: [String:Any] = ["name":entry.text("name"), "parentId":entry.fields["parentId"] ?? NSNull(),
                                  "deletedAt":entry.fields["deletedAt"] ?? NSNull()]
        var fields: [String:Any] = ["from":from]
        if let name { fields["name"] = try validated(name) }
        else { fields["trashed"] = !trash }
        return Change("/api/library/" + entry.id, "PATCH", fields, query:scope)
    }
}
