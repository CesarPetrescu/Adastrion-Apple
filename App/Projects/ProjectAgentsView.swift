// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Project → Agents & work: how the coordinator's workers share the files and how many run at once, and the project's
/// shared Chrome logins (the owner changes them, members read them); then this project's choice in each folder on your
/// computers (each member's own).
struct ProjectAgentsView: View {
    let workspace: Workspace
    @State private var project: Record
    @State private var activity = ScreenActivity()
    @State private var chrome: Bool?
    @State private var folders: [FolderChoice]?
    @State private var foldersProblem: String?
    @State private var codeOff = false
    @State private var allow: FolderChoice?

    struct FolderChoice: Identifiable {
        let folder: Record
        let computer: String
        var row: Record
        var id: String { folder.id }
        var name: String { computer + " / " + folder.text("name", "Folder") }
    }

    init(workspace: Workspace, project: Record) {
        self.workspace = workspace
        _project = State(initialValue: project)
    }

    private var owner: Bool { ProjectAgents.isOwner(project, actor: workspace.account.id) }
    private var mode: String { ProjectAgents.mode(of: project) }
    private var workers: Int { ProjectAgents.workerCount(of: project) }

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    if owner {
                        Picker("Workspaces", selection: Binding(get: { mode }, set: { if $0 != mode { save(.workspaces($0)) } })) {
                            Text("Parallel").tag("parallel")
                            Text("Shared").tag("shared")
                        }
                        .accessibilityIdentifier("agents-workspaces")
                    } else { LabeledContent("Workspaces", value: mode == "shared" ? "Shared" : "Parallel") }
                    Text(ProjectAgents.modeHelp(mode)).font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if owner {
                        Picker("Workers at once", selection: Binding(get: { workers }, set: { if $0 != workers { save(.workers($0)) } })) {
                            ForEach(Array(ProjectAgents.workerChoices), id: \.self) { count in Text(String(count)).tag(count) }
                        }
                        .disabled(mode == "shared")
                        .accessibilityIdentifier("agents-workers")
                    } else { LabeledContent("Workers at once", value: String(workers)) }
                    Text(mode == "shared" ? "A shared workspace runs one worker at a time." : "Model and server capacity can still queue work.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Coordinator") } footer: {
                Text(owner ? "Changes apply to the coordinator's next task." : "Set by the project owner.")
            }
            Section {
                Toggle("Share Chrome logins", isOn: Binding(get: { project.flag("chromePersistence") }, set: { on in
                    if on != project.flag("chromePersistence") { chrome = on }
                }))
                .disabled(!owner)
                .accessibilityIdentifier("agents-chrome")
            } header: { Text("Browser") } footer: {
                Text(owner ? "Saved cookies and logins in regular project chats, for every member. Parallel workers use temporary browsers." : "Set by the project owner.")
            }
            if !codeOff { permissions }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Agents & work")
        .webFallback(workspace, .project(project.id))
        .task { await reload(); await loadFolders() }
        .refreshable { await reload(); await loadFolders() }
        .confirmationDialog(ProjectAgents.chromeWarning(on: chrome ?? true).title, isPresented: Binding(get: { chrome != nil }, set: { if !$0 { chrome = nil } }),
                            titleVisibility: .visible, presenting: chrome) { on in
            Button(ProjectAgents.chromeWarning(on: on).confirm, role: on ? nil : ButtonRole.destructive) { save(.chromeLogins(on)) }
            Button("Cancel", role: .cancel) {}
        } message: { on in Text(ProjectAgents.chromeWarning(on: on).message) }
        .confirmationDialog("Allow \(project.text("name", "this project")) in \(allow?.name ?? "this folder")?",
                            isPresented: Binding(get: { allow != nil }, set: { if !$0 { allow = nil } }), titleVisibility: .visible, presenting: allow) { item in
            Button("Allow") { send(item, "allow") }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Atlas may send this project’s instructions, answers and files to this folder for future tasks without asking each time. You can change it back to Ask or Block here.")
        }
    }

    private var permissions: some View {
        Section {
            if let foldersProblem { Text(foldersProblem).foregroundStyle(.red) }
            if folders == nil && foldersProblem == nil { ProgressView() }
            if folders?.isEmpty == true {
                Text("No folders yet. Add a folder in Adastrion Code on your computer, then choose here.").foregroundStyle(.secondary)
            }
            ForEach(folders ?? []) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Picker(item.name, selection: Binding(get: { item.row.text("policy", "ask") }, set: { choose(item, $0) })) {
                        ForEach(ProjectAgents.policies.indices, id: \.self) { index in
                            Text(ProjectAgents.policies[index].label).tag(ProjectAgents.policies[index].value)
                        }
                    }
                    .accessibilityIdentifier("project-folder-" + item.id)
                    let note = ProjectAgents.folderNote(item.folder)
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
            }
        } header: { Text("Project files allowed on computers") } footer: {
            Text("Allow covers future tasks and file transfers from this project. Ask asks you for each future task. Block stops further project data at the next access check; it cannot erase data already delivered to the computer. Choices belong to your account; other members keep their own.")
        }
    }

    /// One field per change (Core has no revision on it), then the project read again.
    private func save(_ action: ProjectAgents) {
        chrome = nil
        let id = project.id
        activity.run {
            do {
                let answer = try await action.change(for: project, actor: workspace.account.id).send(using: workspace.api)
                project = try ProjectAgents.project(answer, id: id)
            } catch {
                await reload()
                throw error
            }
            await reload()
        }
    }

    private func reload() async {
        let id = project.id
        do {
            guard UUID(uuidString: id) != nil else { throw CoreError("Project unavailable.") }
            let answer = try await workspace.api.call("/api/projects/" + id)
            project = try ProjectAgents.project(answer, id: id)
        } catch { activity.problem = error.localizedDescription }
    }

    private func choose(_ item: FolderChoice, _ policy: String) {
        guard policy != item.row.text("policy", "ask") else { return }
        // Allow is lasting consent: it asks first
        if policy == "allow" { allow = item } else { send(item, policy) }
    }

    private func send(_ item: FolderChoice, _ policy: String) {
        allow = nil
        let id = project.id
        activity.run {
            do {
                let answer = try await FolderAction.project(item.row, policy: policy).change(for: item.folder).send(using: workspace.api)
                guard let row = ProjectAgents.permission(in: answer, project: id) else { throw CoreError("The folder's choice could not be verified.") }
                if let index = folders?.firstIndex(where: { $0.id == item.id }) { folders?[index].row = row }
            } catch {
                await loadFolders()
                throw error
            }
        }
    }

    private func loadFolders() async {
        let id = project.id
        do {
            async let d = workspace.api.call("/api/code/devices")
            async let w = workspace.api.call("/api/code/workspaces")
            let (computers, list) = try await (d, w)
            var rows: [FolderChoice] = []
            for folder in list.records("workspaces") where UUID(uuidString: folder.id) != nil {
                let answer = try await workspace.api.call("/api/code/workspaces/\(folder.id)/projects")
                guard let row = ProjectAgents.permission(in: answer, project: id) else { continue }
                let computer = computers.records("devices").first(where: { $0.id == folder.text("deviceId") })?.text("name", "Computer") ?? "Computer"
                rows.append(FolderChoice(folder: folder, computer: computer, row: row))
            }
            folders = rows
            foldersProblem = nil
        } catch let error as CoreError where error.status == 404 {
            codeOff = true
        } catch { foldersProblem = error.localizedDescription }
    }
}
