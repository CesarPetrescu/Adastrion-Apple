// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import AdastrionClient

extension Record {
    var coordinator: Bool {
        text("agentRole").isEmpty ? text("rootChatId") == id && !flag("ultraLead") : text("agentRole") == "coordinator"
    }
}

/// The project's coordinator: one conversation that plans work and delegates it to agents.
struct CoordinatorView: View {
    let workspace: Workspace
    let project: Record
    @Environment(\.closeSheet) private var close
    @State private var harness = "pi"
    @State private var tools: Record?
    @State private var activity = ScreenActivity()
    private var chat: Record? {
        workspace.chats.first { $0.text("projectId") == project.id && $0.coordinator }
    }

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            if let chat {
                Section {
                    Text(chat.title).font(.headline)
                    Text(chat.text("status").replacingOccurrences(of:"_",with:" ").capitalized).foregroundStyle(.secondary)
                    Button("Open coordinator",systemImage:"bubble.left.and.bubble.right") { workspace.open(chat); close() }
                        .accessibilityIdentifier("coordinator-open")
                    Button("Agents and progress",systemImage:"person.3") { tools = chat }
                }
            } else {
                Section {
                    Text("One place to lead the project").font(.headline)
                    Text("Give the coordinator an outcome. It plans the work, delegates to agents and brings their results back to this conversation.")
                    Picker("Harness",selection:$harness) {
                        Text("Pi").tag("pi")
                        Text("DSH").tag("dsh")
                    }
                    Button(activity.busy ? "Setting up…" : "Set up coordinator") {
                        activity.run {
                            let made = try await workspace.api.call("/api/projects/\(project.id)/coordinator","POST",["harness":harness]).object("chat")
                            guard made.text("projectId") == project.id else { throw CoreError("Coordinator could not be verified.") }
                            workspace.update(made)
                            await workspace.refresh()
                        }
                    }
                }
            }
            Section {
                NavigationLink { ProjectAgentsView(workspace:workspace,project:project) } label: {
                    LabeledContent("Agents & work",value:ProjectAgents.summary(project))
                }.accessibilityIdentifier("coordinator-agents")
            }
            Section { WebFallbackButton(workspace:workspace,page:.coordinator(project.id)) }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Coordinator")
        .onAppear { harness = workspace.account.text("defaultHarness","pi") == "dsh" ? "dsh" : "pi" }
        .sheet(item:$tools) { ChatToolsView(workspace:workspace,chat:$0) }
    }
}

/// The project page: its AI conversations, shared storage and owner actions (members and skills are in ProjectEditor).
struct ProjectOverview: View {
    let workspace: Workspace
    let project: Record
    @Environment(\.closeSheet) private var close
    @Environment(\.dismiss) private var dismiss
    @State private var storage: [Record] = []
    @State private var importing = false
    @State private var exporting = false
    @State private var export: ExportedFile?
    @State private var exportName = ""
    @State private var removing: Record?
    @State private var deleting = false
    @State private var activity = ScreenActivity()
    private var owner: Bool { project.text("role") == "owner" && project.text("ownerId") == workspace.account.id }
    private var root: String { "/api/projects/" + project.id }

    var body: some View {
        List {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            Section("AI conversations") {
                let chats = workspace.chats.filter { $0.text("projectId") == project.id && !$0.managed && !$0.coordinator }
                if chats.isEmpty { Text("No conversations yet.").foregroundStyle(.secondary) }
                ForEach(chats) { chat in
                    Button { workspace.open(chat); close() } label: {
                        VStack(alignment:.leading) {
                            Text(chat.title).lineLimit(1)
                            Text(chat.text("model")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                ForEach(storage,id:\.storageName) { file in
                    HStack {
                        Button(file.storageName,systemImage:"doc") { save(file) }.buttonStyle(.borderless)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount:Int64(file.number("size") ?? 0),countStyle:.file)).font(.caption)
                        Button("Delete \(file.storageName)",systemImage:"trash",role:.destructive) { removing = file }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Button("Upload to storage",systemImage:"square.and.arrow.up") { importing = true }
            } header: { Text("Storage") } footer: { Text("Shared with project members and readable by the project's agents.") }
            if owner {
                Section { Button("Delete project",role:.destructive) { deleting = true } }
            }
            Section { WebFallbackButton(workspace:workspace,page:.project(project.id)) }
        }
        .navigationTitle("Overview")
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            activity.run {
                let file = try await DraftFile.importOriginal(result.get())
                try await workspace.api.uploadToStorage(file,project:project.id)
                await load()
            }
        }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:exportName) { _ in export = nil }
        .confirmationDialog("Delete \(removing?.storageName ?? "") from project storage?",
                            isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { file in
            Button("Delete",role:.destructive) {
                activity.run {
                    _ = try await workspace.api.call(root + "/storage/file","DELETE",query:["name":file.storageName])
                    await load()
                }
            }
        }
        .confirmationDialog("Delete \(project.text("name")) for every member? Its chats, files and group chats go too.",
                            isPresented:$deleting,titleVisibility:.visible) {
            Button("Delete project",role:.destructive) {
                activity.run {
                    _ = try await workspace.api.call(root,"DELETE")
                    await workspace.refresh()
                    close()
                }
            }
        }
    }

    private func load() async {
        do { storage = try await workspace.api.call(root + "/storage").records("entries").filter { $0.text("type") == "file" } }
        catch { activity.problem = error.localizedDescription }
    }

    private func save(_ file: Record) {
        activity.run {
            export = ExportedFile(try await workspace.api.storageFile(project:project.id,name:file.storageName,size:file.number("size") ?? -1))
            exportName = file.storageName
            exporting = true
        }
    }
}

private extension Record {
    var storageName: String { (text("name") as NSString).lastPathComponent }
}
