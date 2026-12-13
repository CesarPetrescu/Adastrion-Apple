// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct RoutineView: View {
    let workspace: Workspace
    let agent: Record
    @State private var routines: [Record] = []
    @State private var name = ""
    @State private var prompt = ""
    @State private var repeating = false
    @State private var schedule = "0 9 * * 1-5"
    @State private var date = Date().addingTimeInterval(3600)
    @State private var busy = false
    @State private var problem: String?
    @State private var page: ServerPage?
    @State private var pending: Change?
    @State private var confirm = false
    @State private var details = ""
    @State private var keys: [String:String] = [:]
    private var zone: String { workspace.account.text("timeZone",TimeZone.current.identifier) }

    var body: some View {
        Form {
            if let problem { Text(problem).foregroundStyle(.red) }
            Section("Saved routines") {
                if routines.isEmpty { Text("No routines yet.").foregroundStyle(.secondary) }
                ForEach(routines) { row in
                    DisclosureGroup(row.text("name")) {
                        Text(row.text("prompt"))
                        Text(summary(row)).font(.caption)
                        if !row.text("message").isEmpty { Text(row.text("message")).foregroundStyle(.secondary) }
                        if row.flag("enabled") {
                            Button("Pause") { prepare(.pause,row,"Pause") }
                        }
                        if row.text("action","task") == "task" && row.text("kind") != "webhook" {
                            if !row.flag("enabled") { Button("Enable") { prepare(.enable,row,"Enable") } }
                            Button("Run now") {
                                let key = keys[row.id] ?? UUID().uuidString
                                keys[row.id] = key
                                prepare(.run(key),row,"Run now")
                            }
                        } else {
                            Button("Review schedule and approvals") { page = .profile(agent.id) }
                        }
                        Button("Delete routine",role:.destructive) { prepare(.delete,row,"Delete") }
                    }
                }
            }
            Section("New task for \(agent.text("name"))") {
                TextField("Name",text:$name)
                TextField("Instructions",text:$prompt,axis:.vertical).lineLimit(3...8)
                Toggle("Repeat",isOn:$repeating)
                if repeating {
                    TextField("Cron expression",text:$schedule)
                    Text(zone).font(.caption)
                } else {
                    DatePicker("Run at",selection:$date,in:Date()...)
                }
                Text("New routines start paused. Review the saved instructions and schedule before enabling.").font(.footnote)
                Button("Save paused routine") {
                    do {
                        let action = RoutineAction.draft(name:name,prompt:prompt,schedule:repeating ? schedule : "",date:date,zone:zone)
                        submit(try action.change(for:agent), creating:true)
                    } catch { problem = error.localizedDescription }
                }.disabled(name.isEmpty || prompt.isEmpty || (repeating && schedule.isEmpty))
            }
        }
        .formStyle(.grouped).navigationTitle("Routines").disabled(busy)
        .task { await load() }.refreshable { await load() }
        .sheet(item:$page,onDismiss:{ Task { await load() } }) { PageSheet(workspace:workspace,page:$0) }
        .confirmationDialog("Confirm routine change",isPresented:$confirm,titleVisibility:.visible) {
            Button("Confirm") { if let pending { submit(pending,creating:false) } }
            Button("Cancel",role:.cancel) {}
        } message: { Text(details) }
    }
    private func summary(_ row: Record) -> String {
        [row.flag("enabled") ? "Enabled":"Paused",row.text("cron",row.text("runAt",row.text("kind"))),row.text("timeZone")].joined(separator:" · ")
    }
    private func prepare(_ action: RoutineAction,_ row: Record,_ verb: String) {
        do {
            pending = try action.change(for:row)
            details = "\(verb) · \(row.text("name"))\n\(summary(row))\n\(row.text("prompt"))"
            confirm = true
        } catch { problem = error.localizedDescription }
    }
    private func load() async {
        do {
            routines = try await workspace.api.call("/api/agent-routines",query:["profileId":agent.id]).records("routines")
            problem = nil
        } catch { problem = error.localizedDescription }
    }
    private func submit(_ change: Change, creating: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await change.send(using:workspace.api)
                if creating { name = ""; prompt = "" }
                if change.path.hasSuffix("/run"), let key = change.body?["requestKey"] as? String {
                    keys = keys.filter { $0.value != key }
                }
                await load()
            } catch { problem = error.localizedDescription }
        }
    }
}
