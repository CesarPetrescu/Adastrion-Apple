// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Separate message failures from decisions and unread results, all from GET /api/attention.
struct InboxView: View {
    let workspace: Workspace
    let updates: Bool
    var finish: (Record?) -> Void = { _ in }
    @State private var items: [Record]?
    @State private var tasks: [Record] = []
    @State private var problem: String?
    @State private var busy = false
    @State private var filter = "All"
    @State private var failures: Bool

    init(workspace: Workspace, updates: Bool, finish: @escaping (Record?) -> Void = { _ in }, failures: Bool = false) {
        self.workspace = workspace
        self.updates = updates
        self.finish = finish
        self._failures = State(initialValue: failures)
    }
    /// A command row waiting for Retry's confirmation.
    @State private var retrying: Record?
    /// Commands sent again: their Retry stays off until a list read after the request ended (`.distantFuture`: in flight).
    @State private var resent: [String: Date] = [:]
    /// Each read and each change bumps it: only the newest read applies, so an older one can't restore a row a change resolved.
    @State private var reads = 0

    private func isUpdate(_ i: Record) -> Bool {
        i.text("kind") == "task" && ["completed","failed","cancelled"].contains(i.text("state")) || i.text("kind") == "watch_update"
    }
    private var shown: [Record] {
        let rows = items ?? []
        if !updates && failures {
            return rows.filter { $0.isMessageFailure && $0.text("state") == "recovery" }
                + rows.filter { $0.isMessageFailure && $0.text("state") == "failed" }
        }
        let all = rows.filter { !$0.isMessageFailure }
        if updates { return all.filter { isUpdate($0) || $0.flag("aged") } }
        let specific = Set(all.filter { ["question","consent"].contains($0.text("kind")) }.map { $0.text("taskId") })
        return all.filter { i in
            !isUpdate(i) && !i.flag("aged") && !(i.text("kind") == "task" && specific.contains(i.text("taskId")))
                && !(i.text("kind") == "question" && !["","user"].contains(i.object("request").object("supervision").text("state")))
        }.filter { filter == "All" || group($0) == filter }
    }

    var body: some View {
        List {
            Problem(text:problem)
            if !updates {
                Picker("Inbox",selection:$failures) {
                    Text("Needs you").tag(false)
                    Text("Failures · \((items ?? []).filter { $0.isMessageFailure }.count)").tag(true)
                }.pickerStyle(.segmented)
            }
            if !updates && !failures {
                Picker("Show",selection:$filter) {
                    ForEach(["All","Questions","Approvals","Problems"],id:\.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
            }
            if items == nil && problem == nil { ProgressView() }
            if items != nil && shown.isEmpty {
                if updates { ContentUnavailableView("No unread results",systemImage:"bell",description:Text("Opening a task marks its result as seen.")) }
                else if failures { ContentUnavailableView("No message failures",systemImage:"checkmark.circle") }
                else { ContentUnavailableView("Nothing needs you",systemImage:"bell",description:Text("Questions and decisions waiting for you.")) }
            }
            ForEach(Array(shown.enumerated()),id:\.offset) { _, item in row(item) }
        }
        .navigationTitle(updates ? "Updates" : failures ? "Failures" : "Needs you")
        .disabled(busy)
        .task { await load() }.refreshable { await load() }
        .confirmationDialog("Send this message again?",isPresented:Binding(get:{retrying != nil},set:{ if !$0 { retrying = nil } }),
                            titleVisibility:.visible,presenting:retrying) { item in
            Button("Send again") { act(.retry,item) }
            Button("Cancel",role:.cancel) {}
        } message: { item in Text(([quoted(item),when(item)].filter { !$0.isEmpty }.joined(separator:" · ") + "\n\n" + warning(item))) }
    }

    private func quoted(_ i: Record) -> String {
        let line = i.object("context").text("firstLine")
        return line.isEmpty ? "" : "“" + line + "”"
    }
    private func when(_ i: Record) -> String {
        ISOTime.date(i.text("createdAt"))?.formatted(date:.abbreviated,time:.shortened) ?? ""
    }
    /// Core's reason, then what a retry does: a message in review may have partly run already.
    private func warning(_ i: Record) -> String {
        [i.object("context").text("why"),
         i.text("state") == "recovery" ? "It may have run partly. Read what already happened in the chat before sending it again: a new copy can repeat its steps."
            : "It is sent again as a new message."].filter { !$0.isEmpty }.joined(separator:" ")
    }

    private func group(_ i: Record) -> String {
        switch i.text("kind") {
        case "question": "Questions"
        case "consent","library_save","memory_review","routine_approval","atlas_action": "Approvals"
        default: "Problems"
        }
    }

    private func label(_ i: Record) -> String {
        switch i.text("kind") {
        case "question": "Question"
        case "consent": "Consent needed"
        case "command": i.text("state") == "recovery" ? "Message needs review" : "Message failed"
        case "library_save": "File to save"
        case "memory_review": "Memories to review"
        case "routine_approval": "A routine waits for your approval"
        case "atlas_action": "Atlas action waits for you"
        case "watch_update": i.object("watchUpdate").text("title","Watch update")
        case "task": i.text("state") == "completed" ? "Result ready" : TaskWords.label(i.merging(["destination":""]))
        default: TaskWords.words(i.text("kind"))
        }
    }

    @ViewBuilder private func row(_ item: Record) -> some View {
        let task = tasks.first { $0.id == item.text("taskId") }
        let chat = workspace.chats.first { $0.id == item.text("chatId") }
        let place = [chat?.title ?? "",workspace.projects.first { $0.id == item.text("projectId") }?.text("name") ?? ""].filter { !$0.isEmpty }
        let card = VStack(alignment:.leading,spacing:4) {
            Text(label(item)).font(.headline)
            if !place.isEmpty { Text(place.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary) }
            if let task { Text(TaskWords.title(task)).font(.callout).lineLimit(2) }
            if !item.object("request").text("title").isEmpty { Text(item.object("request").text("title")).lineLimit(3) }
            if item.text("kind") == "command" && !(quoted(item) + when(item)).isEmpty {
                Text([quoted(item),when(item)].filter { !$0.isEmpty }.joined(separator:" · ")).font(.callout).lineLimit(2)
            }
            if !item.object("reachTarget").text("title").isEmpty { Text("Wants to post in " + item.object("reachTarget").text("title")).font(.callout) }
            if !item.object("context").text("why").isEmpty { Text(item.object("context").text("why")).font(.caption).lineLimit(3) }
        }
        if !item.text("postId").isEmpty && !item.text("taskId").isEmpty {
            // a proposed post is decided on its own card (its post id and digest), opened on the task's post review
            NavigationLink { ReachReview(workspace:workspace,task:item.text("taskId"),tapped:item.text("postId")) } label: { card }
                .accessibilityIdentifier("inbox-" + item.text("key"))
        } else if !item.text("taskId").isEmpty {
            NavigationLink { TaskPage(workspace:workspace,id:item.text("taskId"),finish:finish) } label: { card }
                .accessibilityIdentifier("inbox-" + item.text("key"))
                .swipeActions {
                    if item.text("kind") == "task" && item.text("state") == "needs_input" && !item.text("blockerSeq").isEmpty {
                        Button("Dismiss") { act(.clearBlocker,item) }
                    }
                }
        } else {
            VStack(alignment:.leading,spacing:8) {
                card
                if let held = item.object("context").number("heldPrompts"), held > 0 {
                    Text("Waiting behind this review: \(held)").font(.caption)
                }
                HStack {
                    if item.text("kind") == "command" && (item.object("context").number("heldPrompts") ?? 0) == 0 {
                        let sent = resent[item.text("commandId")] != nil
                        Button(sent ? "Sent again" : "Retry after review…") { retrying = item }.disabled(sent)
                        Button("Dismiss") { act(.dismiss,item) }.disabled(sent)
                    }
                    if let chat { Button("Review conversation") { finish(chat) } }
                }.buttonStyle(.bordered)
            }
        }
    }

    private func act(_ action: InboxAction, _ item: Record) {
        busy = true
        let command = item.text("commandId")
        // a retry that may have reached Core (even if its answer was lost) is never offered again before a fresh list
        if case .retry = action { resent[command] = .distantFuture }
        reads += 1
        Task {
            defer { busy = false }
            var failure: String?
            do { _ = try await action.change(for:item).send(using:workspace.api) } catch { failure = error.localizedDescription }
            if resent[command] != nil { resent[command] = Date() }
            await load()
            if let failure { problem = failure }
        }
    }

    private func load() async {
        let started = Date()
        reads += 1
        let read = reads
        do {
            async let attention = workspace.api.call("/api/attention",query:["include":"device,rooms,memories,check_ins,watches,routines,actions"])
            async let list = workspace.api.call("/api/agent-tasks")
            let (a, t) = try await (attention, list)
            guard read == reads else { return }
            items = a.records("items")
            tasks = t.records("tasks")
            resent = resent.filter { $0.value >= started }
            problem = nil
        } catch { if read == reads { problem = error.localizedDescription } }
    }
}
