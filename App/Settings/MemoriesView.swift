// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Personal (or a project's) memories: remember, search, edit, forget with a short undo, and decide what waits for a look.
struct MemoriesView: View {
    let workspace: Workspace
    let project: String?
    @State private var activity = Activity()
    @State private var memories: [Record] = []
    @State private var review: [Record] = []
    @State private var next = ""
    @State private var query = ""
    @State private var results: [Record]?
    @State private var draft = ""
    @State private var editing: Record?
    @State private var text = ""
    @State private var forgotten: Record?

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if let forgotten {
                Button("Undo forget", systemImage: "arrow.uturn.backward") { run(.restore, forgotten, "Restored") }
            }
            Section("Remember something") {
                TextField("A fact or preference", text: $draft, axis: .vertical).lineLimit(1...4).accessibilityIdentifier("memory-draft")
                Button("Remember") { run(.create(draft), Record(), "Remembered") }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !review.isEmpty {
                Section("Needs your look") {
                    ForEach(review.indices, id: \.self) { index in reviewRow(review[index]) }
                }
            }
            if let results {
                Section("Matches") {
                    if results.isEmpty { Text("No matches.").foregroundStyle(.secondary) }
                    ForEach(results) { row($0) }
                }
            } else {
                Section("Memories") {
                    if memories.isEmpty && !activity.busy { Text("Nothing remembered yet.").foregroundStyle(.secondary) }
                    ForEach(memories) { row($0) }
                    if !next.isEmpty { Button("Load more") { Task { await page(more: true) } } }
                }
            }
        }
        .formStyle(.grouped)
        .searchable(text: $query, prompt: "Search memories")
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: query) { if query.isEmpty { results = nil } }
        .task { await page(more: false) }
        .refreshable { await page(more: false) }
        .sheet(item: $editing) { memory in
            NavigationStack {
                Form {
                    ActivityRows(activity: activity)
                    TextField("Memory", text: $text, axis: .vertical).lineLimit(3...12)
                }
                    .formStyle(.grouped)
                    .disabled(activity.busy)
                    .interactiveDismissDisabled(activity.busy)
                    .navigationTitle("Edit memory")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil }.disabled(activity.busy) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { save(memory) }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || activity.busy)
                        }
                    }
            }
        }
    }

    private var root: String { project.map { "/api/projects/" + $0 + "/memories" } ?? "/api/memories" }

    private func row(_ memory: Record) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(memory.text("content"))
            if memory.flag("unconfirmed") { Text("Saved from an agent workspace. Edit it to confirm.").font(.caption).foregroundStyle(.orange) }
            Text(Words.date(memory.text("updatedAt"))).font(.caption).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { text = memory.text("content"); editing = memory }
            Button("Forget", systemImage: "trash", role: .destructive) { run(.forget, memory, "Forgotten") }
        }
        .swipeActions {
            Button("Forget", role: .destructive) { run(.forget, memory, "Forgotten") }
            Button("Edit") { text = memory.text("content"); editing = memory }
        }
    }

    private func reviewRow(_ item: Record) -> some View {
        let memory = item.object("memory")
        let other = item.object("other")
        let choices = MemoryAction.choices[item.text("reason")] ?? MemoryAction.choices["report"] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text(MemoryAction.title(item)).font(.headline)
            Text(memory.text("content"))
            if !other.text("content").isEmpty { Text(other.text("content")).foregroundStyle(.secondary) }
            HStack {
                ForEach(choices.indices, id: \.self) { index in
                    Button(choices[index].label) { decide(choices[index].action, memory, other) }.buttonStyle(.bordered)
                }
            }
        }
    }

    private func page(more: Bool, keeping: Bool = false) async {
        await activity.run(keeping: keeping) {
            var params = ["limit": "50"]
            if more { params["cursor"] = next }
            let reply = try await workspace.api.call(root, query: params)
            memories = more ? memories + reply.records("memories") : reply.records("memories")
            next = reply.text("next")
            if !more { review = reply.records("review") }
        }
    }

    private func search(keeping: Bool = false) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { results = nil; return }
        await activity.run(keeping: keeping) { results = try await workspace.api.call(root, query: ["q": String(text.prefix(2000))]).records("memories") }
    }

    private func run(_ action: MemoryAction, _ memory: Record, _ message: String) {
        Task {
            await activity.run(message) {
                _ = try await action.change(for: memory, project: project).send(using: workspace.api)
                if case .create(let sent) = action, draft == sent { draft = "" }
                if case .forget = action { forgotten = memory } else { forgotten = nil }
            }
            await refresh()
        }
    }

    /// The edit sheet stays open, with its text, until the server took the change.
    private func save(_ memory: Record) {
        Task {
            await activity.run("Saved") { _ = try await MemoryAction.edit(text).change(for: memory, project: project).send(using: workspace.api) }
            guard activity.problem == nil else { return }
            editing = nil
            await refresh()
        }
    }

    private func refresh() async {
        await page(more: false, keeping: true)
        if results != nil { await search(keeping: true) }
    }

    private func decide(_ action: String, _ memory: Record, _ other: Record) {
        Task {
            await activity.run("Saved") {
                _ = try await MemoryAction.review(action).change(for: memory, project: project, other: other).send(using: workspace.api)
            }
            await page(more: false, keeping: true)
        }
    }
}
