// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Add coworker (`id` nil) or a coworker's About and settings.
struct CoworkerEditor: View {
    let workspace: Workspace
    let id: String?
    @Environment(\.dismiss) private var dismiss
    @State private var agent: Record?
    /// The record the form was filled from: its revision fences Save until a save or Discard my edits.
    @State private var base: Record?
    @State private var form = CoworkerForm()
    @State private var sharing = Record()
    @State private var problem: String?
    @State private var busy = false
    @State private var deletion: Record?
    @State private var keepHomes = true
    @State private var created: String?
    private var creating: Bool { id == nil }
    private var dirty: Bool { base.map { CoworkerForm($0) != form } ?? false }
    private var manager: Bool { creating || agent?.flag("canManage") == true }
    private var owned: [Record] { workspace.projects.filter { $0.text("role") == "owner" } }
    private var levels: [String] {
        (workspace.models.first { $0.id == form.model }?.fields["thinkingLevels"] as? [String]) ?? ["off","low","medium","high"]
    }

    var body: some View {
        Form {
            Problem(text:problem)
            if let created { Section { Label("\(created) was created",systemImage:"checkmark.circle") } }
            if let agent { about(agent) }
            if let agent, let base, dirty, agent.number("revision") != base.number("revision") {
                Section {
                    Text("This coworker changed elsewhere since you started editing. Save is refused until you start again from the current settings.")
                        .foregroundStyle(.orange)
                    Button("Discard my edits",role:.destructive) { adopt(agent,force:true) }
                }
            }
            if manager && (creating || agent != nil) { settings }
            if let agent, agent.flag("canManage") { manage(agent) }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle(creating ? "Add coworker" : agent?.text("name") ?? "Coworker")
        .task { await load() }
        .confirmationDialog("Delete \(agent?.text("name") ?? "")?",isPresented:Binding(get:{deletion != nil},set:{ if !$0 { deletion = nil } }),
                            titleVisibility:.visible) {
            if (deletion?.object("homes").number("own") ?? 0) > 0 {
                Button("Delete, keep my conversations as plain chats",role:.destructive) { keepHomes = true; remove() }
                Button("Delete with my conversations and their files",role:.destructive) { keepHomes = false; remove() }
            } else { Button("Delete agent",role:.destructive) { remove() } }
            Button("Cancel",role:.cancel) {}
        } message: { Text(deletionWords) }
    }

    @ViewBuilder private func about(_ agent: Record) -> some View {
        Section("About") {
            Text(agent.text("description",agent.text("kind") == "atlas" ? "Your lead coworker. It runs work in the background and comes back when it is done or needs you." : "A coworker you can message and hand work to."))
            let line = [agent.text("kind") == "atlas" ? "" : agent.text("role"),agent.text("handle").isEmpty ? "" : "@" + agent.text("handle")].filter { !$0.isEmpty }
            if !line.isEmpty { Text(line.joined(separator:" · ")).font(.caption) }
            if agent.text("state") == "archived" { Text("Archived: it takes no new tasks. Its history stays readable.").foregroundStyle(.secondary) }
            LabeledContent("What it can see",value:seeWords)
            NavigationLink("Access rules") { CoworkerAccess(workspace:workspace,id:agent.id) }
            NavigationLink("Routines") { RoutineView(workspace:workspace,agent:agent) }
            NavigationLink("Work and history") { AgentTasks(workspace:workspace,profile:agent.id) }
            Toggle("Notifications from \(agent.text("name"))",isOn:Binding(get:{ !agent.flag("muted") },set:{ on in
                perform(CoworkerAction.mute(!on),agent)
            }))
            Text(agent.flag("muted") ? "Muted: its tasks don’t notify you. They still run." : "Needs you and results notify you.").font(.caption)
        }
    }

    @ViewBuilder private var settings: some View {
        Section(creating ? "Profile" : "Settings") {
            if creating {
                Picker("Scope",selection:$form.projectId) {
                    Text("Personal").tag("")
                    ForEach(owned) { Text($0.text("name")).tag($0.id) }
                }
            }
            if agent?.text("kind") != "atlas" { TextField("Name",text:$form.name) }
            TextField("Responsibility",text:$form.description,prompt:Text("What it is for, in a line"))
            TextField("Instructions",text:$form.instructions,axis:.vertical).lineLimit(3...12)
            Picker("Harness",selection:$form.harness) {
                Text("Pi").tag("pi")
                Text("DeepSeek Harness").tag("dsh")
            }
            Picker("Model",selection:$form.model) {
                if form.model.isEmpty { Text("Choose a model").tag("") }
                ForEach(workspace.models) { Text($0.text("label",$0.id)).tag($0.id) }
            }
            Picker("Reasoning",selection:$form.thinking) {
                ForEach(levels,id:\.self) { Text($0.capitalized).tag($0) }
            }
            Button(creating ? "Add coworker" : "Save") { save() }
                .disabled(form.name.trimmingCharacters(in:.whitespaces).isEmpty || form.model.isEmpty ||
                          (!creating && !dirty))
                .accessibilityIdentifier("coworker-save")
        }
    }

    @ViewBuilder private func manage(_ agent: Record) -> some View {
        Section("Archive or delete") {
            let archived = agent.text("state") == "archived"
            Button(archived ? "Unarchive" : "Archive") { perform(CoworkerAction.archive(!archived),agent) }
            if agent.text("kind") == "specialist" {
                Button("Delete \(agent.text("name"))…",role:.destructive) { prepareDelete(agent) }
                Text("Its unfinished tasks fail and its routines are removed.").font(.caption)
            }
        }
    }

    private var seeWords: String {
        if sharing.fields.isEmpty { return "Reading…" }
        let projects = sharing.flag("allProjects") ? ["Every project you are in"] : sharing.records("projects").map { $0.text("name") }
        let parts = (sharing.flag("personal") ? ["Personal"] : []) + projects
        return parts.isEmpty ? "Only what a task gives it" : parts.joined(separator:" · ")
    }

    private var deletionWords: String {
        guard let d = deletion else { return "" }
        let live = d.number("liveTasks") ?? 0, routines = d.number("routines") ?? 0, others = d.object("homes").number("others") ?? 0
        var lines = [live > 0 ? "\(live) unfinished \(live == 1 ? "task fails" : "tasks fail") at once." : "No unfinished tasks.",
                     routines > 0 ? "\(routines) \(routines == 1 ? "routine is" : "routines are") removed." : "No routines."]
        if others > 0 { lines.append("\(others) other \(others == 1 ? "member keeps their conversation" : "members keep their conversations") as plain chats.") }
        return lines.joined(separator:"\n")
    }

    private func load() async {
        guard let id else {
            if form.model.isEmpty {
                form.harness = workspace.account.text("defaultHarness","pi")
                form.model = workspace.models.first { $0.id == workspace.account.text("defaultModel") }?.id ?? workspace.models.first?.id ?? ""
            }
            return
        }
        do {
            let next = try await workspace.api.call("/api/agents/\(id)").object("agent")
            guard next.id == id else { throw CoreError("This coworker is not available.") }
            adopt(next)
            problem = nil
            sharing = (try? await workspace.api.call("/api/agents/sharing","POST",["profileId":id]).object("sharing")) ?? Record(["personal":false])
        } catch { problem = error.localizedDescription }
    }

    private func save() {
        run {
            if let agent {
                // fenced on the revision the form was filled from, never the newest one read since
                let saved = try await form.save(base ?? agent).send(using:workspace.api).object("agent")
                if !saved.id.isEmpty { adopt(saved,force:true) } else { await load() }
            } else {
                let made = try await form.create().send(using:workspace.api).object("agent")
                guard !made.id.isEmpty else { throw CoreError("The coworker could not be confirmed. Save again without changes.") }
                created = made.text("name")
                form = CoworkerForm()
                await load()
            }
        }
    }

    private func perform(_ action: CoworkerAction, _ agent: Record) {
        run {
            let result = try await action.change(for:agent).send(using:workspace.api).object("agent")
            if result.id == agent.id { adopt(result) } else { await load() }
        }
    }

    /// The newest record for About; the form and its base follow it only while the form is unchanged (or on Discard).
    private func adopt(_ next: Record, force: Bool = false) {
        if force || !dirty { base = next; form = CoworkerForm(next) }
        agent = next
    }

    private func prepareDelete(_ agent: Record) {
        run { deletion = try await workspace.api.call("/api/agents/\(agent.id)/deletion").object("deletion") }
    }

    private func remove() {
        guard let agent, let revision = deletion?.number("revision") else { return }
        run {
            _ = try await CoworkerAction.delete(keepHomes:keepHomes,revision:revision).change(for:agent).send(using:workspace.api)
            dismiss()
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await work(); problem = nil } catch { problem = error.localizedDescription }
        }
    }
}
