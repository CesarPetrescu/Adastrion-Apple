// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Manage the team: Scheduled, Computers, Learned skills and Archived coworkers.
struct TeamManage: View {
    let workspace: Workspace
    @State private var agents: [Record] = []
    @State private var routines: [Record]?
    @State private var problem: String?
    private var atlas: Record? { agents.first { $0.text("kind") == "atlas" && $0.text("state") == "active" } }

    var body: some View {
        List {
            Problem(text:problem)
            Section("Scheduled") {
                if routines == nil && problem == nil { ProgressView() }
                if routines?.isEmpty == true { Text("Nothing scheduled.").foregroundStyle(.secondary) }
                ForEach(sorted) { routine in
                    if let owner = agents.first(where: { $0.id == routine.text("profileId") }) {
                        NavigationLink { RoutineView(workspace:workspace,agent:owner) } label: {
                            LabeledContent {
                                Text(routine.flag("enabled") ? routine.text("nextRunAt").isEmpty ? "On" : "Next " + when(routine.text("nextRunAt")) : "Paused")
                            } label: {
                                Text(routine.text("name"))
                                Text(owner.text("name") + " · " + routine.text("cron",routine.text("runAt",routine.text("kind")))).font(.caption)
                            }
                        }
                    }
                }
                if let atlas {
                    NavigationLink { RoutineView(workspace:workspace,agent:atlas) } label: {
                        LabeledContent("New routine",value:"\(atlas.text("name")) sets it up with you")
                    }
                }
            }
            Section("Computers") {
                if !workspace.codeEnabled { Text("Adastrion Code is not on for this account.").foregroundStyle(.secondary) }
                else {
                    NavigationLink { DevicesView(workspace:workspace) } label: {
                        LabeledContent("Your computers",value:"\(workspace.devices.filter { $0.flag("online") }.count) of \(workspace.devices.count) online")
                    }
                }
            }
            Section("Learned skills") {
                NavigationLink("Drafts saved from finished work") { SkillsView(workspace:workspace) }
                NavigationLink("Project permissions") { PermissionsView(workspace:workspace) }
            }
            Section("Archived coworkers") {
                let archived = agents.filter { $0.text("state") == "archived" }
                if archived.isEmpty { Text("None.").foregroundStyle(.secondary) }
                ForEach(archived) { agent in
                    NavigationLink { CoworkerEditor(workspace:workspace,id:agent.id) } label: { LabeledContent(agent.text("name"),value:"History only") }
                }
            }
        }
        .navigationTitle("Manage")
        .task { await load() }.refreshable { await load() }
    }

    private var sorted: [Record] {
        (routines ?? []).sorted {
            $0.flag("enabled") != $1.flag("enabled") ? $0.flag("enabled") : $0.text("nextRunAt","~") < $1.text("nextRunAt","~")
        }
    }

    private func when(_ iso: String) -> String {
        guard let date = ISO8601DateFormatter.fractional.date(from:iso) ?? ISO8601DateFormatter().date(from:iso) else { return iso }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func load() async {
        do {
            async let roster = workspace.api.call("/api/agents")
            async let list = workspace.api.call("/api/agent-routines")
            let (a, r) = try await (roster, list)
            agents = a.records("agents")
            routines = r.records("routines")
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return f
    }()
}
