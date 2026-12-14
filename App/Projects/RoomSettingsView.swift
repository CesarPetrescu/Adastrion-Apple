// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A group chat's or thread's settings: name and topic, your notifications, its agent, threads and deletion.
struct RoomSettingsView: View {
    let workspace: Workspace
    let project: String
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var room = Record()
    @State private var agent = Record()
    @State private var prefs = Record()
    @State private var threads: [Record] = []
    @State private var status = Record()
    @State private var name = ""
    @State private var topic = ""
    @State private var confirm = ""
    @State private var deleting = false
    @State private var pausing = false
    @State private var activity = ScreenActivity()
    private var can: Record { room.object("can") }
    private var thread: Bool { room.text("kind") == "thread" }

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            if room.id.isEmpty && activity.problem == nil { ProgressView() }
            if !room.id.isEmpty && !thread {
                Section("Chat") {
                    TextField("Name",text:$name).autocorrectionDisabled()
                    TextField("Topic",text:$topic,axis:.vertical).lineLimit(1...4)
                    if can.flag("rename") {
                        Button("Save name and topic") {
                            // one PATCH of the edited fields at the loaded revision: a concurrent change answers 409
                            change(.details(name:name == room.text("title") ? nil : name,topic:topic == room.text("topic") ? nil : topic))
                        }.disabled(name == room.text("title") && topic == room.text("topic"))
                    } else { Text("The chat's creator or the project owner can change these.").font(.caption) }
                }.disabled(!can.flag("rename"))
            }
            if !room.id.isEmpty {
                Section("Your notifications") {
                    Picker("Notify me about",selection:Binding(get:{ prefs.text("level","all") },set:{ level in
                        change(nil) { _ = try await GroupAction.notifications(level).change(for:room,account:workspace.account.id).send(using:workspace.api) }
                    })) {
                        Text("All").tag("all")
                        Text("Mentions").tag("mentions")
                        Text("Nothing").tag("off")
                    }
                    if thread {
                        Toggle("Follow this thread",isOn:Binding(get:{ prefs.flag("followed") },set:{ change(.follow($0)) }))
                    }
                }
            }
            if status.flag("work") && !thread && !agent.fields.isEmpty {
                Section {
                    Picker("When the agent joins in",selection:Binding(get:{ agent.text("mode","") },set:{ change(.mode($0.isEmpty ? nil : $0)) })) {
                        Text("Project default · " + label(agent.text("effectiveMode"))).tag("")
                        ForEach(RoomChange.modes.indices,id:\.self) { i in Text(RoomChange.modes[i].1).tag(RoomChange.modes[i].0) }
                    }.disabled(!agent.object("can").flag("configure"))
                    Toggle("Pause all agents",isOn:Binding(get:{ !room.text("pausedAt").isEmpty },set:{ if $0 { pausing = true } else { change(.pause(false)) } }))
                        .disabled(!room.text("pausedAt").isEmpty && !can.flag("brakeOff"))
                } header: { Text("Agent") } footer: {
                    Text(room.text("pausedAt").isEmpty ? "Pausing stops every agent here at its next step until someone resumes." :
                            "Paused: nothing new starts until you resume.")
                }
            }
            // Access: your rules here (a thread's are its group chat's); hidden where the server has no Access
            if !room.id.isEmpty { RoomAccessSection(workspace:workspace,project:project,room:id) }
            if !thread && !threads.isEmpty {
                Section("Threads") {
                    ForEach(threads) { item in
                        NavigationLink {
                            GroupConversation(workspace:workspace,project:project,id:item.id)
                        } label: {
                            VStack(alignment:.leading) {
                                Text(item.object("root").text("body","Thread")).lineLimit(2)
                                Text("\(item.number("replyCount") ?? 0) replies" + ((item.number("unread") ?? 0) > 0 ? " · \(item.number("unread")!) unread" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityIdentifier("thread-" + item.id)
                    }
                }
            }
            if can.flag("delete") {
                Section {
                    if !thread { TextField("Type \(room.text("title")) to delete it",text:$confirm).autocorrectionDisabled() }
                    Button(thread ? "Delete this thread" : "Delete this chat",role:.destructive) { deleting = true }
                        .disabled(!thread && confirm.trimmingCharacters(in:.whitespaces) != room.text("title"))
                } footer: { Text("It goes for everyone. The project owner can restore it for 7 days.") }
            }
            if !room.id.isEmpty { NavigationLink("Access") { AccessRoomPage(workspace:workspace,id:id) }.accessibilityIdentifier("room-access") }
            Section { WebFallbackButton(workspace:workspace,page:.group(project,id)) }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(thread ? "Thread settings" : "Chat settings")
        .task { await load() }
        .confirmationDialog("Pause every agent in #\(room.text("title"))?",isPresented:$pausing,titleVisibility:.visible) {
            Button("Pause agents",role:.destructive) { change(.pause(true)) }
        } message: { Text("Each agent stops at its next step and nothing new starts until someone resumes.") }
        .confirmationDialog(thread ? "Delete this thread?" : "Delete #\(room.text("title"))?",isPresented:$deleting,titleVisibility:.visible) {
            Button("Delete",role:.destructive) {
                change(.delete(confirm:confirm)) { dismiss() }
            }
        }
    }

    private func label(_ mode: String) -> String { RoomChange.modes.first { $0.0 == mode }?.1 ?? "Off" }

    private func send(_ change: RoomChange) async throws {
        _ = try await change.change(for:room,agent:agent).send(using:workspace.api)
    }

    private func change(_ change: RoomChange?, then: @escaping @MainActor () async throws -> Void = {}) {
        activity.run {
            if let change { try await send(change) }
            try await then()
            if case .some(.delete) = change { return }
            await load()
        }
    }

    private func load() async {
        do {
            let fresh = try await workspace.api.call("/api/rooms/" + id).object("room")
            guard fresh.id == id, fresh.text("projectId") == project else { throw CoreError("Group unavailable.") }
            room = fresh
            name = fresh.text("title")
            topic = fresh.text("topic")
            prefs = try await workspace.api.call("/api/rooms/\(id)/prefs").object("prefs")
            status = try await workspace.api.call("/api/rooms/status")
            if status.flag("work") && !thread { agent = try await workspace.api.call("/api/rooms/\(id)/agent") }
            if !thread { threads = try await workspace.api.call("/api/rooms/\(id)/threads").records("threads") }
        } catch { activity.problem = error.localizedDescription }
    }
}
