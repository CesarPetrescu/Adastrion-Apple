// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct GroupsView: View {
    let workspace: Workspace
    let group: Record
    @State private var rooms: [Record] = []
    @State private var title = ""
    @State private var topic = ""
    @State private var key = UUID().uuidString
    @State private var page: ServerPage?
    @State private var problem: String?
    @State private var busy = false
    @State private var archived = false
    @State private var confirm = false

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            Toggle("Show archived",isOn:$archived)
            Section("Group chats") {
                ForEach(rooms) { room in
                    Button { page = .group(group.id,room.id) } label: {
                        VStack(alignment:.leading) {
                            Text(room.text("title"))
                            if !room.text("topic").isEmpty { Text(room.text("topic")).font(.caption) }
                        }
                    }
                }
                if rooms.isEmpty && problem == nil { Text("No group chats here.").foregroundStyle(.secondary) }
            }
            if !archived && problem == nil {
                Section("New group chat") {
                    TextField("Title",text:$title).onChange(of:title) { key = UUID().uuidString }
                    TextField("Topic",text:$topic,axis:.vertical).onChange(of:topic) { key = UUID().uuidString }
                    Button("Create group chat") { confirm = true }.disabled(title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationTitle(group.text("name")).disabled(busy)
        .task(id:archived) { await reload() }
        .refreshable { await reload() }
        .confirmationDialog("Create “\(title)” for members of \(group.text("name"))?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Create") { create() }
            Button("Cancel",role:.cancel) {}
        }
        .sheet(item:$page,onDismiss:{ Task { await reload() } }) { WebPanel(workspace:workspace,page:$0) }
    }
    private func reload() async {
        do {
            let response = try await workspace.api.call("/api/projects/\(group.id)/rooms",query:["archived":archived ? "1":"0"])
            guard !Task.isCancelled else { return }
            rooms = response.records("rooms")
            problem = nil
        } catch { if !Task.isCancelled { rooms = []; problem = error.localizedDescription } }
    }
    private func create() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let body = ["title":title,"topic":topic,"requestKey":key]
                let room = try await workspace.api.call("/api/projects/\(group.id)/rooms","POST",body).object("room")
                guard !room.id.isEmpty else { throw CoreError("Creation could not be verified.") }
                title = ""; topic = ""
                await reload()
                page = .group(group.id,room.id)
            } catch { problem = error.localizedDescription }
        }
    }
}
