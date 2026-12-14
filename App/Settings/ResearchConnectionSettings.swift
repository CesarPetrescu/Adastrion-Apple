// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Settings → Research: the person's own Ledger. The key is write-only: sent once, never shown again.
struct ResearchConnectionSettings: View {
    let workspace: Workspace
    @State private var activity = Activity()
    @State private var state: Record?
    @State private var url = ""
    @State private var key = ""
    @State private var replacing = false
    @State private var disconnecting = false
    @State private var slug = ""
    @State private var project = ""

    var body: some View {
        Form {
            ActivityRows(activity: activity)
            if let state {
                let c = state.object("connection")
                if c.fields.isEmpty || replacing { connectForm(state) } else { connected(c, state) }
            } else if !activity.busy {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Disconnect your Ledger?", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { send(.disconnect, "Ledger disconnected") }
        } message: { Text("Research running from it stops now. Your runs, their chats and files stay here; Adastrion forgets the key.") }
    }

    @ViewBuilder private func connectForm(_ state: Record) -> some View {
        if !replacing {
            Text("Research runs on your own Ledger instance." + (state.flag("server") ? " Until you connect yours, research uses the server's Ledger." : ""))
                .foregroundStyle(.secondary)
        }
        Section {
            TextField("https://ledger.example.com", text: $url).autocorrectionDisabled().accessibilityIdentifier("ledger-url")
            SecureField("API key", text: $key).accessibilityIdentifier("ledger-key")
            Button(replacing ? "Save" : "Connect") { connect() }.disabled(url.isEmpty || key.isEmpty)
            if replacing { Button("Cancel") { replacing = false; key = "" } }
        } header: { Text(replacing ? "Change Ledger or key" : "Connect your Ledger") } footer: {
            Text("In Ledger: Agents → API keys, with permission to dispatch research. Adastrion checks the key before saving it and never shows it again or gives it to an agent.")
        }
        Section("What is Ledger?") {
            Text("Ledger is a self-hosted project notebook for your assistants. You create research tasks in it; Adastrion runs each one here until it is done, in a private chat that keeps its files.")
                .font(.footnote)
        }
    }

    @ViewBuilder private func connected(_ c: Record, _ state: Record) -> some View {
        if !c.text("message").isEmpty { Text(c.text("message")).foregroundStyle(.red) }
        Section("Your Ledger") {
            LabeledContent("Ledger", value: c.text("url"))
            if let ledger = URL(string: c.text("url") + "/admin/handoffs") { Link("Open Ledger", destination: ledger) }
            LabeledContent("Status", value: status(c))
            Toggle("Run research", isOn: Binding(get: { c.flag("enabled") }, set: { on in send(.enable(on), on ? "Research is on" : "Research is off") }))
                .accessibilityIdentifier("ledger-enabled")
            Button("Test connection") { test() }
        }
        Section("Model and hours") {
            ResearchOptions(workspace: workspace, connection: c) { values in send(.options(values), "Research options saved") }
        }
        Section {
            ForEach(state.records("links"), id: \.slugKey) { link in
                HStack {
                    LabeledContent(link.text("slug"), value: link.text("name"))
                    Button("Unlink") { send(.link(slug: link.text("slug"), project: nil), "Unlinked") }.buttonStyle(.borderless)
                }
            }
            TextField("Ledger project slug", text: $slug).autocorrectionDisabled()
            Picker("Your project", selection: $project) {
                Text("Choose a project").tag("")
                ForEach(state.records("projects")) { Text($0.text("name")).tag($0.id) }
            }
            Button("Link project") { send(.link(slug: slug, project: project), "Linked") }.disabled(slug.isEmpty || project.isEmpty)
        } header: { Text("Ledger projects") } footer: { Text("Research from a linked Ledger project can publish chosen files into your project.") }
        Section {
            Button("Change Ledger or key") { url = c.text("url"); replacing = true }
            Button("Disconnect Ledger", role: .destructive) { disconnecting = true }
        }
    }

    private func status(_ c: Record) -> String {
        if !c.text("message").isEmpty { return c.text("message") }
        if !c.flag("enabled") { return "Research is off" }
        return c.text("keyName").isEmpty ? "Connected" : "Connected · " + c.text("keyName")
    }

    private func load() async {
        await activity.run { state = try await workspace.api.call("/api/research/connection") }
    }

    private func connect() {
        Task {
            await activity.run("Ledger connected") {
                _ = try await ResearchAction.connect(url: url, key: key).change().send(using: workspace.api)
                key = ""
                replacing = false
            }
            key = ""
            let message = activity.done, problem = activity.problem
            await load()
            activity.done = message
            if problem != nil { activity.problem = problem }
        }
    }

    private func test() {
        Task {
            await activity.run {
                let reply = try await ResearchAction.test.change().send(using: workspace.api)
                activity.done = "Connected as " + reply.text("key", "your key")
            }
        }
    }

    private func send(_ action: ResearchAction, _ message: String) {
        Task {
            await activity.run(message) {
                _ = try await action.change().send(using: workspace.api)
                if case .link = action { slug = ""; project = "" }
            }
            let message = activity.done, problem = activity.problem
            await load()
            activity.done = message
            if problem != nil { activity.problem = problem }
        }
    }
}

private extension Record { var slugKey: String { text("slug") } }

/// Harness, model, runs at once and hours: one Save.
struct ResearchOptions: View {
    let workspace: Workspace
    let connection: Record
    var title = "Save options"
    let save: ([String: Any]) -> Void
    @State private var harness = "pi"
    @State private var model = ""
    @State private var concurrency = 1
    @State private var start = ""
    @State private var end = ""
    @State private var zone = ""

    private var models: [Record] {
        workspace.models.filter { !($0.flag("premium") && !$0.flag("verified")) && (harness == "pi" || !$0.flag("piOnly")) }
    }

    var body: some View {
        Picker("Harness", selection: $harness) {
            Text("Pi").tag("pi")
            Text("DeepSeek Harness").tag("dsh")
        }
        Picker("Model", selection: $model) {
            if !models.contains(where: { $0.id == model }) { Text(model.isEmpty ? "Choose" : model).tag(model) }
            ForEach(models) { Text($0.text("label", $0.id)).tag($0.id) }
        }
        Stepper("Runs at once · \(concurrency)", value: $concurrency, in: 1...6)
        TextField("From (HH:MM, empty for any time)", text: $start)
        TextField("Until (HH:MM)", text: $end)
        TextField("Time zone", text: $zone)
        Button(title) {
            save(["harness": harness, "model": model, "concurrency": concurrency, "windowStart": start, "windowEnd": end, "timeZone": zone])
        }
        .onAppear {
            harness = connection.text("harness", "pi")
            model = connection.text("model")
            concurrency = connection.number("concurrency") ?? 1
            start = connection.text("windowStart")
            end = connection.text("windowEnd")
            zone = connection.text("timeZone", TimeZone.current.identifier)
        }
    }
}
