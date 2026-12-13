// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Research: whose Ledger serves you, what it has queued, and your runs. Research starts from tasks in your Ledger.
struct ResearchView: View {
    let workspace: Workspace
    let close: () -> Void
    @State private var activity = Activity()
    @State private var data: Record?

    var body: some View {
        List {
            ActivityRows(activity: activity)
            if let data { content(data) } else if !activity.busy { ProgressView() }
        }
        .navigationTitle("Research")
        .webFallback(workspace, .research)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .refreshable { await load() }
    }

    @ViewBuilder private func content(_ data: Record) -> some View {
        Section {
            if !data.flag("connected") {
                Text("Research runs on your own Ledger instance. Connect yours in Settings → Research.")
                NavigationLink("Connect your Ledger") { SettingsScreen(workspace: workspace, tab: .research) }
            } else if data.text("via") == "server" {
                Text("You have no Ledger of your own, so research runs from the server's.")
            } else {
                Text(data.text("message", data.flag("enabled") ? "New tasks start here within its hours." : "Research is off. Saved runs stay available."))
                if let url = URL(string: data.text("url") + "/admin/handoffs"), !data.text("url").isEmpty { Link("Open Ledger", destination: url) }
            }
        } header: { Text("Your Ledger") } footer: {
            Text("Research runs until done and keeps its files. Review a result in Ledger, then continue the topic or publish chosen files to a linked project.")
        }
        if !data.text("error").isEmpty { Text(data.text("error") + " Saved runs are shown below.").foregroundStyle(.red) }
        let queued = data.records("tasks").filter { $0.text("status") == "queued" }
        if !queued.isEmpty {
            Section("Queued in Ledger") {
                ForEach(queued) { task in LabeledContent(task.text("title"), value: task.text("project_slug")) }
            }
        }
        Section("Runs") {
            if data.records("runs").isEmpty {
                Text(data.flag("connected") ? "No research runs yet. Create a research task in your Ledger; it starts here." : "No research runs yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(data.records("runs")) { run in
                NavigationLink {
                    ResearchRunView(workspace: workspace, run: run, connected: data.flag("connected"), close: close) { await load() }
                } label: {
                    VStack(alignment: .leading) {
                        Text(run.text("title"))
                        Text(ResearchAction.state(run) + " · started " + Words.date(run.text("startedAt"))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("research-run-" + run.id)
            }
        }
    }

    private func load() async {
        await activity.run { data = try await workspace.api.call("/api/research") }
    }
}

struct ResearchRunView: View {
    let workspace: Workspace
    @State var run: Record
    let connected: Bool
    let close: () -> Void
    let changed: () async -> Void
    @State private var activity = Activity()
    @State private var stopping = false
    private var project: Record? { workspace.projects.first { $0.id == run.text("projectId") } }
    private var accepted: Bool { run.text("outcome") == "accepted" }

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                LabeledContent("State", value: ResearchAction.state(run))
                LabeledContent("Started", value: Words.date(run.text("startedAt")))
                if (run.number("attempt") ?? 1) > 1 { LabeledContent("Attempt", value: String(run.number("attempt") ?? 1)) }
                if !run.text("reason").isEmpty { Text(run.text("reason")) }
                if let project { LabeledContent("Project", value: project.text("name")) }
                if !run.strings("publishedPaths").isEmpty {
                    LabeledContent("Published", value: run.strings("publishedPaths").map { $0.split(separator: "/").last.map(String.init) ?? $0 }.joined(separator: ", "))
                }
            }
            Section("Run") {
                if !run.text("chatId").isEmpty {
                    Button("Open chat & files") {
                        let id = run.text("chatId")
                        workspace.open(workspace.chats.first { $0.id == id } ?? Record(["id": id, "researchRunId": run.id]))
                        close()
                    }
                }
                if let url = URL(string: run.text("ledgerUrl") + "/admin/handoffs/" + run.text("taskId")), !run.text("ledgerUrl").isEmpty {
                    Link("Open in Ledger", destination: url)
                }
                if connected && accepted {
                    NavigationLink("Continue research") { ResearchFollowUp(workspace: workspace, run: run) { await changed() } }
                    if project?.text("role", "owner") == "owner" && run.strings("publishedPaths").isEmpty && project != nil {
                        NavigationLink("Publish files") { ResearchPublish(workspace: workspace, run: run, project: project?.text("name") ?? "") { await reload() } }
                    }
                }
                if !connected && accepted { Text("Connect your Ledger in Settings → Research to continue this research or publish its files.").font(.footnote) }
            }
            if run.text("state") != "ended" {
                Section { Button("Stop run", role: .destructive) { stopping = true } } footer: { Text("The workspace is kept; Ledger may try again.") }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle(run.text("title"))
        .confirmationDialog("Stop this research run?", isPresented: $stopping, titleVisibility: .visible) {
            Button("Stop run", role: .destructive) { stop() }
        } message: { Text("The workspace is kept. Ledger may queue another attempt under the task's retry policy.") }
    }

    private func reload() async {
        await activity.run {
            if let fresh = try await workspace.api.call("/api/research", query: ["run": run.id]).records("runs").first(where: { $0.id == run.id }) { run = fresh }
        }
        await changed()
    }

    private func stop() {
        Task {
            await activity.run("Stopping") { _ = try await ResearchAction.stop.change(for: run).send(using: workspace.api) }
            await reload()
        }
    }
}

struct ResearchFollowUp: View {
    let workspace: Workspace
    let run: Record
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var title = ""
    @State private var objective = ""
    @State private var acceptance = ""

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                TextField("Title", text: $title)
                TextField("What should this research add?", text: $objective, axis: .vertical).lineLimit(3...8)
                TextField("Acceptance criteria · one per line", text: $acceptance, axis: .vertical).lineLimit(3...8)
            } footer: { Text("Runs until done with this task's project and harness. The accepted result and its files carry into a new private chat.") }
            Button("Queue follow-up") { queue() }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Continue research")
        .onAppear { if title.isEmpty { title = "Follow-up: " + run.text("title") } }
    }

    private func queue() {
        Task {
            await activity.run("Follow-up queued in Ledger") {
                _ = try await ResearchAction.follow(title: title, objective: objective, acceptance: acceptance).change(for: run).send(using: workspace.api)
            }
            if activity.problem == nil { await done(); dismiss() }
        }
    }
}

struct ResearchPublish: View {
    let workspace: Workspace
    let run: Record
    let project: String
    let done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var folder = "outputs"
    /// The folder's rows, each with its full path in the run: set together with `folder`, only from the latest answer.
    @State private var entries: [Record] = []
    @State private var chosen: [String] = []
    @State private var request = 0

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            Section {
                if !folder.isEmpty {
                    Button("Parent folder", systemImage: "arrow.up") { open(folder.split(separator: "/").dropLast().joined(separator: "/")) }
                }
                if entries.isEmpty && !activity.busy { Text("This folder is empty.").foregroundStyle(.secondary) }
                ForEach(entries.indices, id: \.self) { index in entryRow(entries[index]) }
            } header: { Text("/workspace/" + folder) } footer: {
                Text("Choose up to 10 files, 25 MiB each. Members of \(project) will be able to open them; all other files stay private.")
            }
            if !chosen.isEmpty {
                Section("Selected") { ForEach(chosen, id: \.self) { Text($0) } }
                Button("Publish to project") { publish() }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("Publish files")
        .task { await load(folder) }
    }

    @ViewBuilder private func entryRow(_ entry: Record) -> some View {
        let path = entry.text("path")
        if entry.text("type") == "dir" {
            Button { open(path) } label: { Label(entry.text("name"), systemImage: "folder") }
        } else if entry.text("type") == "file" {
            let selected = chosen.contains(path)
            Button {
                if selected { chosen.removeAll { $0 == path } } else { chosen.append(path) }
            } label: {
                Label(entry.text("name") + " · " + ByteCountFormatter.string(fromByteCount: Int64(entry.number("size") ?? 0), countStyle: .file),
                      systemImage: selected ? "checkmark.circle.fill" : "circle")
            }
            .disabled(!selected && (chosen.count >= 10 || (entry.number("size") ?? 0) > 25 * 1024 * 1024))
        }
    }

    private func open(_ path: String) {
        Task { await load(path) }
    }

    /// A failed or overtaken listing changes nothing: the rows on screen stay those of the folder named above them.
    private func load(_ path: String) async {
        request += 1
        let mine = request
        await activity.run {
            let rows = try await workspace.api.call("/api/research/" + run.id + "/files", query: ["path": path]).records("entries")
            guard mine == request else { return }
            folder = path
            entries = rows.map { $0.merging(["path": path.isEmpty ? $0.text("name") : path + "/" + $0.text("name")]) }
        }
    }

    private func publish() {
        Task {
            await activity.run("Published to " + project) {
                _ = try await ResearchAction.publish(chosen).change(for: run).send(using: workspace.api)
            }
            if activity.problem == nil { await done(); dismiss() }
        }
    }
}
