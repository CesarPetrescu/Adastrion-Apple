// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum ChatLink: Equatable, Identifiable {
    case existing(String)
    case draft(text: String, model: String, effort: String)
    public var id: String {
        if case .existing(let id) = self { return id }
        return "draft"
    }

    /// The app scheme mirrors the HTTPS origin. A link can only fill a draft or select an existing chat.
    public init(_ value: String, origin: Origin) throws {
        let address = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let invalid = CoreError("Use a chat or draft link from your signed-in server.")
        guard address.count <= 8_000, var parts = URLComponents(string:address), parts.fragment == nil else { throw invalid }
        if parts.scheme?.lowercased() == "adastrion-code" { parts.scheme = "https" }
        guard let url = parts.url, origin.contains(url), parts.percentEncodedPath == parts.path else { throw invalid }
        if let prefix = ["/c/","/code/sessions/"].first(where:{ parts.path.hasPrefix($0) }), parts.query == nil {
            let id = String(parts.path.dropFirst(prefix.count))
            guard UUID(uuidString:id) != nil else { throw invalid }
            self = .existing(id.lowercased())
            return
        }
        let items = parts.queryItems ?? []
        guard parts.path == "/new", items.allSatisfy({ ["q","model","effort"].contains($0.name) }),
              Set(items.map(\.name)).count == items.count,
              let text = items.first(where: { $0.name == "q" })?.value, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw invalid
        }
        self = .draft(text:text,model:items.first(where:{$0.name == "model"})?.value ?? "",
                      effort:items.first(where:{$0.name == "effort"})?.value ?? "")
    }

    public func options(models: [Record]) -> [String:String] {
        guard case .draft(_,let id,let effort) = self,
              let option = models.first(where: { $0.id == id && !id.isEmpty }) else { return [:] }
        var values = ["model":id]
        if option.strings("thinkingLevels").contains(effort) { values["thinking"] = effort }
        return values
    }
}
