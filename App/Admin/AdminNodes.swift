// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Admin → Sandboxes and nodes: the server's limit, each node with the actions its state allows, and each chat's sandbox,
/// which can be stopped or moved to another node.
struct AdminSandboxes: View {
    let workspace: Workspace
    @State private var page = AdminPage()
    @State private var limits = Record()
    @State private var nodes: [Record] = []
    @State private var limit = 6
    @State private var stopping: Record?
    @State private var acting: (node: Record, action: NodeAction)?
    @State private var cap = ""
    @State private var moving: Record?

    private var serverCap: Int { limits.number("agentSandboxes") ?? limit }

    var body: some View {
        Form {
            ActivityRows(activity: page.activity)
            Section {
                Stepper("Agent sandboxes at once · \(limit)", value: $limit, in: 1...50)
                Button("Save limit") { Task { await page.send(workspace, .sandboxLimit(limit), then: "/api/admin/sandboxes"); await reload(keeping: true) } }
                    .disabled(limit == limits.number("agentSandboxes"))
            } header: { Text("Limit") } footer: {
                Text("For everyone on this server; more wait their turn. \(limits.number("runningSandboxes") ?? 0) running now · default \(limits.number("defaultAgentSandboxes") ?? 0).")
            }
            if nodes.count > 1 { ForEach(nodes, id: \.nodeKey) { node in nodeSection(node) } }
            Section("Chat sandboxes") {
                if page.data.records("sandboxes").isEmpty { Text("No sandboxes running.").foregroundStyle(.secondary) }
                ForEach(page.data.records("sandboxes"), id: \.chatKey) { s in
                    HStack {
                        RowTitle(title: s.text("chatTitle", "Untitled agent chat"),
                                 detail: "\(s.text("userEmail")) · \(NodeAction.name(Record(["id": s.text("node", "local")]))) · active \(Words.date(s.text("lastActiveAt")))"
                                    + (s.text("pendingTarget").isEmpty ? "" : " · next start prefers " + s.text("pendingTarget")))
                        Spacer()
                        StatePill(text: s.text("state").capitalized, tint: s.text("state") == "running" ? .green : .secondary)
                    }
                    .swipeActions {
                        Button("Stop", role: .destructive) { stopping = s }
                        if nodes.count > 1 { Button("Move") { moving = s } }
                    }
                    .contextMenu {
                        if nodes.count > 1 { Button("Move to another node") { moving = s } }
                        Button("Stop sandbox", role: .destructive) { stopping = s }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(page.activity.busy)
        .navigationTitle("Sandboxes and nodes")
        .task { await reload() }
        .refreshable { await reload() }
        .confirmationDialog("Stop this sandbox?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }), titleVisibility: .visible) {
            Button("Stop", role: .destructive) {
                if let s = stopping { Task { await page.send(workspace, .stopSandbox(s.text("chatId")), then: "/api/admin/sandboxes", "Stopped") } }
            }
        } message: { Text("Its workspace is kept; it starts again when the chat runs.") }
        .confirmationDialog(dialogTitle, isPresented: Binding(get: { acting != nil && ![NodeAction.cap, .confirmPowerOff].contains(acting!.action) }, set: { if !$0 { acting = nil } }),
                            titleVisibility: .visible) {
            if let node = acting?.node, let action = acting?.action {
                if action == .drain {
                    Button("Drain, let running chats finish") { run(node, action) }
                    Button("Drain and move running chats now", role: .destructive) { run(node, action, force: true) }
                } else {
                    Button(action.title, role: action == .disable ? ButtonRole.destructive : nil) { run(node, action) }
                }
            }
        } message: { Text(dialogMessage) }
        .alert(dialogTitle, isPresented: Binding(get: { acting?.action == .cap }, set: { if !$0 { acting = nil } })) {
            TextField("Empty for the server's cap", text: $cap)
            Button("Save") { if let node = acting?.node { run(node, .cap, cap: Int(cap.filter(\.isNumber))) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("1 to 8192 sandboxes on this node.") }
        .sheet(isPresented: Binding(get: { acting?.action == .confirmPowerOff }, set: { if !$0 { acting = nil } })) {
            if let node = acting?.node { PowerOffSheet(node: node) { run(node, .confirmPowerOff, confirmed: true) } }
        }
        .sheet(item: Binding(get: { moving.map(MovingChat.init) }, set: { moving = $0?.chat })) { item in
            MoveSheet(workspace: workspace, chat: item.chat, sandboxes: page.data.records("sandboxes"), targets: NodeAction.targets(nodes, for: item.chat, serverCap: serverCap), serverCap: serverCap) { words in
                await reload(keeping: true)
                page.activity.done = words
            }
        }
    }

    @ViewBuilder private func nodeSection(_ n: Record) -> some View {
        Section {
            HStack {
                RowTitle(title: NodeAction.name(n),
                         detail: "\(n.number("running") ?? 0) running · \(n.number("starting") ?? 0) starting · \(NodeAction.free(n, serverCap: serverCap)) of \(n.number("cap") ?? serverCap) free")
                Spacer()
                StatePill(text: NodeAction.status(n), tint: StatePill.tint(n.text("state")))
            }
            if (n.number("heldWorkspaces") ?? 0) > 0 { LabeledContent("Workspaces held", value: String(n.number("heldWorkspaces") ?? 0)) }
            if n.text("state") == "draining" && !n.flag("drained") {
                Text(n.text("drainMode") == "force" ? "Moving running chats" : "Waiting for running chats to finish").font(.caption).foregroundStyle(.secondary)
            }
            if !n.text("downSince").isEmpty { LabeledContent("Down since", value: Words.date(n.text("downSince"))) }
            if !n.text("reason").isEmpty { Text(n.text("reason")).font(.caption).foregroundStyle(.orange) }
            ForEach(n.records("blockers"), id: \.chatKey) { b in
                LabeledContent(b.text("chatTitle", b.text("chatId")), value: b.text("reason")).font(.caption)
            }
            let actions = NodeAction.available(n)
            if !actions.isEmpty {
                HStack {
                    ForEach(actions, id: \.self) { action in
                        Button(action.title, role: [NodeAction.disable, .confirmPowerOff].contains(action) ? ButtonRole.destructive : nil) {
                            cap = n.number("cap").map(String.init) ?? ""
                            acting = (n, action)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("node-\(n.text("id"))-\(action.rawValue)")
                    }
                }
            }
        }
    }

    private var dialogTitle: String { acting.map { "\($0.action.title) · \(NodeAction.name($0.node))" } ?? "" }
    private var dialogMessage: String {
        switch acting?.action {
        case .drain?: "No new sandboxes start here. Moving running chats now pauses their runs; they continue elsewhere."
        case .disable?: "No sandboxes start here until you turn this node on again."
        case .activate?: "The node takes work once every activation check passes."
        default: "This node can take new work again."
        }
    }

    private func run(_ node: Record, _ action: NodeAction, cap: Int? = nil, force: Bool = false, confirmed: Bool = false) {
        acting = nil
        Task {
            await page.activity.run("Updated \(NodeAction.name(node))") {
                let change = try action.change(for: node, cap: cap, force: force, confirmed: confirmed)
                let reply = try await workspace.admin { try await change.send(using: workspace.api) }
                if action == .activate { try NodeAction.activated(reply) }
            }
            await reload(keeping: true)
        }
    }

    private func reload(keeping: Bool = false) async {
        await page.load(workspace, "/api/admin/sandboxes", keeping: keeping)
        if let value = try? await workspace.admin({ try await workspace.api.call("/api/admin/server-limits") }) {
            limits = value
            limit = value.number("agentSandboxes") ?? limit
        }
        nodes = ((try? await workspace.admin { try await workspace.api.call("/api/admin/sandbox-nodes") })?.records("nodes") ?? [])
            .sorted { $0.text("id") == "local" && $1.text("id") != "local" }
    }
}

private struct MovingChat: Identifiable {
    let chat: Record
    var id: String { chat.text("chatId") }
}

/// Confirming a node's VM is powered off: the sentence is ticked first.
private struct PowerOffSheet: View {
    let node: Record
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ticked = false
    var body: some View {
        NavigationStack {
            Form {
                Text("Check the VM in its host console first. Confirming while it is running can corrupt files.").foregroundStyle(.orange)
                Toggle(NodeAction.powerOffText, isOn: $ticked)
            }
            .formStyle(.grouped)
            .navigationTitle("Confirm powered off · \(NodeAction.name(node))")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) { Button("Confirm") { confirm(); dismiss() }.disabled(!ticked) }
            }
        }
    }
}

/// Moving a chat's sandbox: a destination with room, and, when other chats share its workspace, all of them after review.
private struct MoveSheet: View {
    let workspace: Workspace
    let chat: Record
    let sandboxes: [Record]
    let targets: [Record]
    let serverCap: Int
    let finished: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var activity = Activity()
    @State private var target = ""
    @State private var force = false
    @State private var group: [Record] = []

    var body: some View {
        NavigationStack {
            Form {
                ActivityRows(activity: activity)
                LabeledContent(chat.text("chatTitle", "Untitled agent chat"), value: "From " + NodeAction.name(Record(["id": chat.text("node", "local")])))
                if !group.isEmpty {
                    Section {
                        ForEach(group, id: \.chatKey) { member in
                            let row = sandboxes.first { $0.text("chatId") == member.text("chatId") } ?? Record()
                            HStack {
                                RowTitle(title: member.text("chatTitle", "Untitled agent chat"), detail: row.text("userEmail", "Owner unavailable"))
                                Spacer()
                                StatePill(text: row.text("state", "stopped").capitalized, tint: row.text("state") == "running" ? .green : .secondary)
                            }
                        }
                    } header: { Text("These chats share its workspace") } footer: { Text("They move together. Review all of them before moving.") }
                }
                Section("Destination") {
                    if targets.isEmpty { Text("No active node has room right now.").foregroundStyle(.secondary) }
                    Picker("Node", selection: $target) {
                        Text("Choose").tag("")
                        ForEach(targets, id: \.nodeKey) { n in Text("\(NodeAction.name(n)) · \(NodeAction.free(n, serverCap: serverCap)) free").tag(n.text("id")) }
                    }
                }
                if running {
                    Toggle("Continue running chats on arrival", isOn: $force)
                } else {
                    Text("The next start uses this node if it has room.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Move sandbox")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(activity.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(group.isEmpty ? "Move" : "Move all \(group.count)") { move() }.disabled(target.isEmpty || activity.busy)
                }
            }
            .interactiveDismissDisabled(activity.busy)
        }
    }

    private var running: Bool { NodeAction.running(chat, group: group, sandboxes: sandboxes) }

    private func move() {
        Task {
            await activity.run {
                let change = try NodeAction.move(chat.text("chatId"), to: target, force: running && force, group: group.map { $0.text("chatId") })
                let titles = Dictionary((group + [chat]).map { ($0.text("chatId"), $0.text("chatTitle")) }) { first, _ in first }
                switch try await workspace.admin({ try await workspace.api.moveSandbox(change, titles: titles) }) {
                case .group(let chats): group = chats; throw CoreError("Other chats share this workspace. Review them, then move all of them.")
                case .done(let words):
                    await finished(words)
                    dismiss()
                }
            }
        }
    }
}

private extension Record {
    var chatKey: String { text("chatId") }
    var nodeKey: String { text("id") }
}
