// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS)
import SwiftUI
import AdastrionHost

struct MacProjectPermissions: View {
    private struct Choice: Identifiable {
        let project: ProjectAccess, policy: ProjectAccess.Policy
        var id: String { project.id }
    }
    let folder: HostState.Folder
    @State private var choice: Choice?
    @State private var rows: [ProjectAccess] = []
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Project data").font(.title2.bold())
            Text(folder.path).font(.caption.monospaced()).textSelection(.enabled)
            Text("Allow sends instructions, answers and files to this folder automatically. Ask prompts for each task. Blocking future access keeps copies already delivered.").foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(.red) }
            List(rows) { row in
                HStack {
                    Text(row.name)
                    Spacer()
                    Picker("Access",selection:Binding(get:{ row.policy },set:{ choice = Choice(project:row,policy:$0) })) {
                        Text("Ask").tag(ProjectAccess.Policy.ask)
                        Text("Allow").tag(ProjectAccess.Policy.allow)
                        Text("Block").tag(ProjectAccess.Policy.deny)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:210)
                }
            }.disabled(busy)
            .overlay {
                if busy { ProgressView() }
                else if rows.isEmpty && problem == nil { Text("No accessible projects") }
            }
            HStack {
                Button("Reload") { Task { await load() } }.disabled(busy)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(minWidth:480,minHeight:380)
        .task { await load() }
        .confirmationDialog("Change project access?",isPresented:Binding(get:{choice != nil},set:{ if !$0 { choice = nil } }),
                            titleVisibility:.visible,presenting:choice) { c in
            Button(c.policy == .allow ? "Always allow" : c.policy == .ask ? "Ask each time" : "Block") {
                Task { await load(c) }
            }
            Button("Cancel",role:.cancel) {}
        } message: { c in
            Text(verbatim:c.project.name + "\n" + folder.path + "\n" + (ThisMac.shared.state?.account.email ?? ""))
        }
    }

    private func load(_ change: Choice? = nil) async {
        guard let host = ThisMac.shared.host else { problem = "Sign in on this Mac again."; return }
        busy = true; problem = nil
        defer { busy = false }
        do {
            if let change { rows = try await host.setProject(change.project,policy:change.policy) }
            else { rows = try await host.projects(folder) }
        } catch { problem = error.localizedDescription; rows = [] }
    }
}
#endif
