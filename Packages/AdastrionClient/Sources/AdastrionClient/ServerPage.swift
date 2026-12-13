// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Complex editors and approval prompts use the signed-in server's own UI.
public enum ServerPage: Hashable, Identifiable {
    case coworker, manage, skills, inbox, attention, updates, admin, research, schedules, projects, files, code, permissions
    case agent(String), profile(String), access(String), task(String), chat(String), codeChat(String)
    case project(String), board(String), continuous(String), coordinator(String), group(String,String)
    case settings(Preference)

    public enum Preference: String, CaseIterable {
        case profile, appearance, notifications, email, defaults, browsers, memories, access, mcps, git, apiKeys = "api-keys", research
        public var title: String {
            switch self {
            case .mcps: "MCP connections"
            case .git: "Git keys"
            case .apiKeys: "API keys"
            case .email: "Email notifications"
            case .research: "Research connection"
            case .profile: "Profile and usage"
            case .access: "Access rules"
            case .browsers: "Browser storage"
            case .defaults: "Chat defaults"
            default: rawValue.capitalized
            }
        }
    }

    public var id: Self { self }

    public func url(on origin: Origin, admin isAdmin: Bool) throws -> URL {
        func checked(_ id: String) throws -> String {
            guard UUID(uuidString:id) != nil else { throw CoreError("This item has no valid identifier.") }
            return id
        }
        var components = URLComponents(url:origin.url,resolvingAgainstBaseURL:false)!
        switch self {
        case .coworker: components.path = "/team/new"
        case .manage: components.path = "/team/manage"
        case .skills: components.path = "/team/skills"
        case .inbox: components.path = "/team/activity/needs-you"
        case .attention: components.path = "/agents/attention"
        case .updates: components.path = "/team/activity/updates"
        case .agent(let id): components.path = try "/agents/" + checked(id) + "/tasks"
        case .profile(let id): components.path = try "/team/@" + checked(id) + "/about"
        case .access(let id): components.path = try "/team/@" + checked(id) + "/access"
        case .task(let id): components.path = try "/agents/tasks/" + checked(id)
        case .chat(let id): components.path = try "/c/" + checked(id)
        case .codeChat(let id): components.path = try "/code/sessions/" + checked(id)
        case .project(let id): components.path = try "/p/" + checked(id)
        case .board(let id): components.path = try "/p/" + checked(id) + "/board"
        case .continuous(let id): components.path = try "/p/" + checked(id) + "/continuous"
        case .coordinator(let id): components.path = try "/p/" + checked(id) + "/coordinator"
        case .group(let project,let room): components.path = try "/p/" + checked(project) + "/rooms/" + checked(room)
        case .admin:
            guard isAdmin else { throw CoreError("An administrator account is required.") }
            components.path = "/admin"
        case .research: components.path = "/research"
        case .schedules: components.path = "/automations"
        case .projects: components.path = "/projects"
        case .files: components.path = "/files"
        case .code: components.path = "/code/devices"
        case .permissions: components.path = "/code/permissions"
        case .settings(let option):
            components.path = "/settings"
            components.queryItems = [URLQueryItem(name:"tab",value:option.rawValue)]
        }
        guard let url = components.url, origin.contains(url) else { throw CoreError("Invalid address.") }
        return url
    }
}

public extension Origin {
    func contains(_ other: URL) -> Bool {
        other.scheme?.lowercased() == "https" && other.host?.lowercased() == url.host?.lowercased()
            && (other.port ?? 443) == (url.port ?? 443) && other.user == nil && other.password == nil
    }
}
