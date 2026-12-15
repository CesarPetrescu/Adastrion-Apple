// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct WorkspaceTool: Identifiable {
    public let id = UUID()
    public let entry: URL
    public let destination: Origin
    public let title: String

    public init(on origin:Origin, chat:String, response:Record, preview:Bool) throws {
        let start = response.text(preview ? "entryUrl":"url")
        guard UUID(uuidString:chat) != nil, let url = URL(string:start), origin.contains(url),
              url.query == nil, url.fragment == nil else { throw CoreError("Unexpected workspace address.") }
        if preview {
            guard response.text("chatId") == chat, UUID(uuidString:response.id) != nil,
                  url.path.hasPrefix("/preview/\(response.id)/"), url.pathComponents.count == 4,
                  let remote = URLComponents(string:response.text("url")), remote.path == url.path || remote.path == url.path + "/" else {
                throw CoreError("This preview belongs to another workspace.")
            }
            var base = remote
            base.path = ""
            destination = try Origin(base.string ?? "")
            entry = url; title = response.text("name","Preview")
        } else {
            guard url.pathComponents == ["/","workspace",chat] else { throw CoreError("This editor belongs to another workspace.") }
            destination = try Origin(response.text("origin"))
            entry = url.appending(queryItems:[URLQueryItem(name:"folder",value:"/workspace")])
            title = "VS Code"
        }
        guard !destination.contains(origin.url) else { throw CoreError("The workspace needs a separate origin.") }
    }

    public func permits(_ url: URL) -> Bool {
        url == entry || (destination.contains(url) && (url.path == entry.path || url.path.hasPrefix(entry.path + "/")))
    }
    public static func power(chat:String, preview:String? = nil, minutes:Int?) throws -> Change {
        guard UUID(uuidString:chat) != nil else { throw CoreError("Select an agent workspace.") }
        if let preview, UUID(uuidString:preview) == nil { throw CoreError("Invalid preview.") }
        let base = preview.map { "/api/previews/\($0)" } ?? "/api/chats/\(chat)/sandbox"
        guard let minutes else { return Change(base+"/stop") }
        guard [5,15,30,60].contains(minutes) else { throw CoreError("Choose a workspace duration.") }
        return Change(base+"/start","POST",["minutes":minutes])
    }
}
