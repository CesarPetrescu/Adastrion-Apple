// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Team, Atlas and Code settings pages that are native now; any other server page still opens on the web.
struct TeamPage: View {
    let workspace: Workspace
    let page: ServerPage
    var finish: (Record?) -> Void = { _ in }

    static func native(_ page: ServerPage) -> Bool {
        switch page {
        case .coworker, .manage, .skills, .inbox, .attention, .updates, .schedules, .code, .permissions,
             .agent, .profile, .access, .task: true
        default: false
        }
    }

    var body: some View {
        if Self.native(page) { screen.webFallback(workspace,page) } else { WebPanel(workspace:workspace,page:page) }
    }

    @ViewBuilder private var screen: some View {
        switch page {
        case .coworker: CoworkerEditor(workspace:workspace,id:nil)
        case .profile(let id): CoworkerEditor(workspace:workspace,id:id)
        case .access(let id): CoworkerAccess(workspace:workspace,id:id)
        case .agent(let id): AgentTasks(workspace:workspace,profile:id,finish:finish)
        case .task(let id): TaskPage(workspace:workspace,id:id,finish:finish)
        case .manage: TeamManage(workspace:workspace)
        case .skills: SkillsView(workspace:workspace)
        case .updates: InboxView(workspace:workspace,updates:true,finish:finish)
        case .schedules: AutomationsView(workspace:workspace)
        case .code: DevicesView(workspace:workspace)
        case .permissions: PermissionsView(workspace:workspace)
        default: InboxView(workspace:workspace,updates:false,finish:finish)
        }
    }
}

/// A server page shown as a sheet: a native screen gets its own navigation and Done.
struct PageSheet: View {
    let workspace: Workspace
    let page: ServerPage
    var finish: (Record?) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if TeamPage.native(page) {
            NavigationStack {
                TeamPage(workspace:workspace,page:page) { chat in dismiss(); finish(chat) }
                    .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Done") { dismiss() } } }
            }
            #if os(macOS)
            .frame(minWidth:560,minHeight:540)
            #endif
        } else { WebPanel(workspace:workspace,page:page) }
    }
}

private struct WebFallback: ViewModifier {
    let workspace: Workspace
    let page: ServerPage
    @State private var open: ServerPage?
    func body(content: Content) -> some View {
        content
            .toolbar { ToolbarItem(placement:.secondaryAction) { Button("Open on web",systemImage:"globe") { open = page } } }
            .sheet(item:$open) { WebPanel(workspace:workspace,page:$0) }
    }
}

extension View {
    func webFallback(_ workspace: Workspace, _ page: ServerPage) -> some View { modifier(WebFallback(workspace:workspace,page:page)) }
}

/// A one-line problem with the server's words.
struct Problem: View {
    let text: String?
    var body: some View { if let text { Text(text).foregroundStyle(.red) } }
}
