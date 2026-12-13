// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Learned skills: drafts saved from finished work are reviewed and turned on or off here.
struct SkillsView: View {
    let workspace: Workspace
    @State private var skills: [Record]?
    @State private var scope = "all"
    @State private var problem: String?
    private var shown: [Record] {
        (skills ?? []).filter { scope == "all" || (scope == "personal" ? $0.text("projectId").isEmpty : $0.text("projectId") == scope) }
    }

    var body: some View {
        List {
            Text("Save a finished task as a skill from its details. Review it here, then choose it in a coworker's settings.").font(.callout)
            Picker("Skill scope",selection:$scope) {
                Text("All scopes").tag("all")
                Text("Personal").tag("personal")
                ForEach(workspace.projects) { Text($0.text("name")).tag($0.id) }
            }
            Problem(text:problem)
            if skills == nil && problem == nil { ProgressView() }
            if skills != nil && shown.isEmpty { Text("No learned skills in this scope yet.").foregroundStyle(.secondary) }
            ForEach(shown) { skill in
                NavigationLink { SkillReview(workspace:workspace,id:skill.id) } label: {
                    HStack {
                        VStack(alignment:.leading,spacing:2) {
                            Text(skill.text("name")).font(.headline)
                            Text(([place(skill)] + (skill.text("description").isEmpty ? [] : [skill.text("description")])).joined(separator:" · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Text(skill.text("status") == "draft" ? "Review draft" : skill.flag("enabled") ? "Active" : "Off")
                            .font(.caption).foregroundStyle(skill.text("status") == "draft" ? Color.orange : Color.secondary)
                    }
                }.accessibilityIdentifier("skill-" + skill.id)
            }
            NavigationLink("Project permissions") { PermissionsView(workspace:workspace) }
        }
        .navigationTitle("Learned skills")
        .task { await load() }.refreshable { await load() }
    }

    private func place(_ skill: Record) -> String {
        skill.text("projectId").isEmpty ? "Personal" : workspace.projects.first { $0.id == skill.text("projectId") }?.text("name") ?? "Project"
    }

    private func load() async {
        do {
            skills = try await workspace.api.call("/api/agent-skills",query:["includeActive":"true"]).records("skills")
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

/// Review always loads the version and its current permissions; activation never uses an unreviewed edit.
struct SkillReview: View {
    let workspace: Workspace
    @State var id: String
    @Environment(\.dismiss) private var dismiss
    @State private var skill: Record?
    @State private var body_ = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var discarding = false
    private var dirty: Bool { skill.map { body_ != $0.text("body") } ?? false }

    var body: some View {
        Form {
            Problem(text:problem)
            if let skill {
                Section {
                    Text(skill.text("name")).font(.headline)
                    Text("\(skill.text("projectId").isEmpty ? "Personal · only you" : "Shared with a project") · \(skill.text("status") == "draft" ? "Draft" : skill.flag("enabled") ? "Active" : "Disabled")")
                        .font(.caption)
                    Text("Review the instructions for private details and mistakes before activating. Automatic redaction helps, but cannot catch everything. Skills add guidance, not permissions.")
                        .font(.callout)
                }
                Section("Skill instructions · SKILL.md") {
                    TextEditor(text:$body_).font(.system(.callout,design:.monospaced)).frame(minHeight:220)
                        .disabled(!skill.flag("canEdit"))
                }
                if skill.text("status") == "draft" {
                    Section {
                        Text(skill.flag("canActivate") ? "Activation makes this version available for new tasks. Select it in agent settings to use it." :
                                "The project owner must activate this draft.").font(.caption)
                        if skill.flag("canEdit") { Button("Save edits") { act(.save(body_)) }.disabled(!dirty || body_.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
                        if skill.flag("canActivate") { Button("Activate skill") { act(.activate) }.disabled(dirty) }
                        if skill.flag("canDiscard") { Button("Discard draft",role:.destructive) { discarding = true } }
                    }
                } else {
                    Section {
                        Toggle("Enabled",isOn:Binding(get:{ skill.flag("enabled") },set:{ act(.enable($0)) }))
                            .disabled(!skill.flag("canActivate")).accessibilityIdentifier("skill-enabled")
                        Text(skill.flag("canActivate") ? "Available for new tasks. Running tasks keep their saved versions." : "The project owner manages this skill.").font(.caption)
                    }
                }
            } else if problem == nil { ProgressView() }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle("Review skill")
        .task(id:id) { await load() }
        .confirmationDialog("Discard this draft?",isPresented:$discarding,titleVisibility:.visible) {
            Button("Discard draft",role:.destructive) { act(.discard) }
            Button("Cancel",role:.cancel) {}
        } message: { Text("Its instructions will be deleted. The original task stays unchanged.") }
    }

    private func load() async {
        do {
            async let one = workspace.api.call("/api/agent-skills/\(id)")
            async let list = workspace.api.call("/api/agent-skills",query:["includeActive":"true"])
            let (detail, all) = try await (one, list)
            guard let permissions = all.records("skills").first(where: { $0.id == id }) else {
                throw CoreError("This version is no longer available. Reload the skills list.")
            }
            let next = permissions.merging(detail.object("skill").fields)
            skill = next
            body_ = next.text("body")
            problem = nil
        } catch { skill = nil; problem = error.localizedDescription }
    }

    private func act(_ action: SkillAction) {
        guard let skill else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await action.change(for:skill).send(using:workspace.api).object("skill")
                if case .discard = action { dismiss(); return }
                // an edit saves a new draft version
                if case .save = action, !result.id.isEmpty { id = result.id } else { await load() }
            } catch { problem = error.localizedDescription }
        }
    }
}
