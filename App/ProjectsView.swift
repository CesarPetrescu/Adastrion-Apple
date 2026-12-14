// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ProjectsView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var invitations: [Record] = []
    @State private var problem: String?
    @State private var busy = false
    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if !invitations.isEmpty {
                Section("Invitations") {
                    ForEach(invitations.indices, id:\.self) { i in
                        let invitation = invitations[i]
                        VStack(alignment: .leading, spacing: 8) {
                            Text(invitation.text("projectName")).font(.headline)
                            Text(invitation.text("invitedBy")).foregroundStyle(.secondary)
                            HStack {
                                Button("Accept") { respond(invitation, accept:true) }.accessibilityIdentifier("invitation-accept")
                                Button("Decline", role:.destructive) { respond(invitation, accept:false) }
                            }.buttonStyle(.bordered)
                        }
                    }
                }
            }
            Section("Membership and settings") {
                ForEach(workspace.projects) { project in
                    NavigationLink {
                        ProjectEditor(workspace:workspace, group:project)
                    } label: {
                        LabeledContent(project.text("name"), value:project.text("role").capitalized)
                    }.accessibilityIdentifier("manage-project-" + project.id)
                }
                if workspace.projects.isEmpty { Text("No projects yet.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Manage projects")
        .disabled(busy)
        .toolbar { Button("Done") { dismiss() } }
        .task { await load() }
        .refreshable { await workspace.refresh(); await load() }
    }

    private func load() async {
        do { invitations = try await workspace.api.call("/api/project-invitations").records("invitations"); problem = nil }
        catch { problem = error.localizedDescription }
    }

    private func respond(_ invitation: Record, accept: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await ProjectAction.invitation(accept:accept).change(for:invitation,actor:workspace.account.id).send(using:workspace.api)
                await workspace.refresh()
                await load()
            } catch { problem = error.localizedDescription }
        }
    }
}

struct ProjectEditor: View {
    let workspace: Workspace
    let group: Record
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var instructions = ""
    @State private var email = ""
    @State private var members: [Record] = []
    @State private var skills: [Record] = []
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmation: String?
    @State private var page: ServerPage?
    @State private var pending: ProjectAction?
    private var owner: Bool { group.text("role") == "owner" && group.text("ownerId") == workspace.account.id }
    var body: some View {
        Form {
            if let problem { Text(problem).foregroundStyle(.red) }
            Section("Project") {
                TextField("Project name",text:$name)
                TextField("Shared instructions",text:$instructions,axis:.vertical).lineLimit(3...10)
                if owner {
                    Button("Save changes") { submit(.edit(name:name,instructions:instructions)) }
                }
            }.disabled(!owner)
            NavigationLink("Project files") {
                LibraryView(workspace:workspace,place:LibraryLocation(project:group.id),title:group.text("name"))
            }
            Section("Collaboration") {
                NavigationLink("Group chats") { GroupsView(workspace:workspace,group:group) }
                    .accessibilityIdentifier("project-groups")
                NavigationLink("Project board") { BoardView(workspace:workspace,project:group) }.accessibilityIdentifier("project-board")
                NavigationLink("Coordinator and workers") { CoordinatorView(workspace:workspace,project:group) }
                NavigationLink("Agents & work") { ProjectAgentsView(workspace:workspace,project:group) }.accessibilityIdentifier("project-agents")
                if workspace.account.flag("isAdmin") {
                    NavigationLink("Continuous work") { ContinuousView(workspace:workspace,project:group).adminOnly(workspace) }
                }
                NavigationLink("Conversations and storage") { ProjectOverview(workspace:workspace,project:group) }
                NavigationLink("Access") { AccessProjectPage(workspace:workspace,id:group.id) }.accessibilityIdentifier("project-access")
                Button("Open on web") { page = .project(group.id) }
            }
            Section("Members") {
                ForEach(members) { member in
                    memberRow(member)
                }
                if owner {
                    TextField("Account email",text:$email).autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                        #endif
                    Button("Invite member") {
                        pending = .invite(email)
                        confirmation = "Invite \(email) to join \(name) and access shared chats and files?"
                    }.disabled(email.isEmpty)
                }
            }
            if !skills.isEmpty {
                Section("Project skills") {
                    ForEach(skills) { skill in
                        Toggle(skill.text("name"),isOn:Binding(get:{skill.flag("enabled")},set:{
                            submit(.skill(skill.id,enabled:$0))
                        })).disabled(!owner)
                    }
                }
            }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle(group.text("name"))
        .refreshesAccount(workspace)
        .sheet(item:$page) { WebPanel(workspace:workspace,page:$0) }
        .confirmationDialog(confirmation ?? "", isPresented: Binding(get:{confirmation != nil}, set:{if !$0 {confirmation = nil}}), titleVisibility:.visible) {
            Button("Confirm") { if let pending { submit(pending) } }
            Button("Cancel",role:.cancel) { pending = nil }
        }
        .task {
            name = group.text("name")
            instructions = group.text("instructions")
            await load()
        }
    }

    private func memberRow(_ member: Record) -> some View {
        let address = member.text("email")
        let canTransfer = owner && member.text("status") == "active"
        return HStack {
            VStack(alignment:.leading) {
                Text(member.text("name",address))
                Text(member.text("status") == "invited" ? "Invited" : member.text("role").capitalized)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if member.text("role") == "member" && (owner || member.id == workspace.account.id) {
                Menu {
                    if canTransfer {
                        Button("Transfer ownership") {
                            pending = .transfer(member)
                            confirmation = "Make \(address) the owner of \(name)? You will become a member."
                        }
                    }
                    Button(owner ? "Remove access" : "Leave project", role:.destructive) {
                        pending = .remove(member)
                        confirmation = "Remove \(address) from \(name)?"
                    }
                } label: { Label("Member actions",systemImage:"ellipsis.circle").labelStyle(.iconOnly) }
            }
        }
    }

    private func load() async {
        do {
            members = try await workspace.api.call("/api/projects/\(group.id)/members").records("members")
            skills = try await workspace.api.call("/api/projects/\(group.id)/skills").records("skills")
        } catch { problem = error.localizedDescription }
    }

    private func submit(_ action: ProjectAction) {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                _ = try await action.change(for:group,actor:workspace.account.id).send(using:workspace.api)
                await workspace.refresh()
                switch action {
                case .transfer, .edit: dismiss()
                case .remove(let member) where member.id == workspace.account.id: dismiss()
                default: email = ""; await load()
                }
            } catch { problem = error.localizedDescription }
        }
    }
}
