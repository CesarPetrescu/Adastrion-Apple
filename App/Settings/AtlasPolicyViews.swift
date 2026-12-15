// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

private struct DecisionSummary: View {
    let decision: Record
    var body: some View {
        Text(decision.text("verdict","Check access")).font(.headline)
        Text(decision.text("because")).font(.callout)
        ForEach(decision.records("gates").map { $0.text("label") },id:\.self) {
            Label($0,systemImage:"info.circle").font(.caption)
        }
    }
}

struct AtlasWhatIf: View {
    let workspace: Workspace
    @State private var action = "chat_post"
    @State private var place = ""
    @State private var answer: Record?
    @State private var problem: String?
    private var chats:[Record] {
        workspace.chats.filter { action == "code_work" ? $0.isCode : !$0.isCode && !$0.managed && $0.text("agentProfileId").isEmpty }
    }
    var body: some View {
        Form {
            Picker("If Atlas wants to",selection:$action) {
                Text("Post").tag("chat_post")
                Text("Read").tag("chat_read")
                Text("Work in Code").tag("code_work")
            }.onChange(of:action) { _,_ in place = "" }
            Picker("Where",selection:$place) {
                Text("Choose a place").tag("")
                if action == "code_work" {
                    ForEach(workspace.devices) { d in Text(d.text("name")).tag("d"+d.id) }
                }
                ForEach(chats) { c in Text(c.title).tag("c"+c.id) }
            }
            Problem(text:problem)
            if let answer { Section("Current access") { DecisionSummary(decision:answer) } }
            Text("Checking a rule makes no changes.").font(.footnote).foregroundStyle(.secondary)
        }.formStyle(.grouped).navigationTitle("What if")
        .task(id:[action,place]) {
            answer = nil; problem = nil
            guard !place.isEmpty else { return }
            do {
                let query = try AtlasPolicy.explain(action,id:String(place.dropFirst()),device:place.hasPrefix("d"))
                let result = try await query.send(using:workspace.api)
                if !Task.isCancelled { answer = result.object("decision") }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

struct AtlasSession: View {
    let workspace: Workspace
    let chat: Record
    @State private var session: Record?
    @State private var posts: [Record] = []
    @State private var problem: String?
    @State private var busy = false
    @State private var pending: Change?
    var body: some View {
        Form {
            Problem(text:problem)
            if let session {
                let work = session.object("work")
                Section("Code access") {
                    DecisionSummary(decision:work.object("decision"))
                    if let revision = work.number("revision") {
                        Menu(work.text("label","Choose a rule")) {
                            ForEach(["inherit","ask","allow","deny"],id:\.self) { value in
                                Button(value == "inherit" ? "Use computer setting" : value.capitalized) {
                                    do {
                                        let change = try AtlasPolicy.write(id:chat.id,policy:value,revision:revision)
                                        if value == "allow" { pending = change } else { apply(change) }
                                    } catch { problem = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                if !posts.isEmpty {
                    Section("Waiting for you") {
                        ForEach(posts) { post in
                            NavigationLink(post.text("coworkerName","Atlas") + " · Review request") {
                                ReachReview(workspace:workspace,task:post.text("taskId"),tapped:post.id)
                            }
                        }
                    }
                }
            } else if problem == nil { ProgressView() }
        }
        .formStyle(.grouped).navigationTitle("Atlas in this session")
        .task { await load() }
        .disabled(busy)
        .confirmationDialog("Let Atlas run commands in this session without asking each time?",isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending = nil } }),titleVisibility:.visible,presenting:pending) { change in
            Button("Always allow") { apply(change) }
            Button("Cancel",role:.cancel) {}
        } message: { _ in Text(chat.title + " · Commands run with your computer account's permissions.") }
    }
    private func apply(_ change:Change) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { _ = try await change.send(using:workspace.api); await load() }
            catch { let message = error.localizedDescription; await load(); problem = message }
        }
    }
    private func load() async {
        do {
            let item = try await workspace.api.call("/api/reach/sessions/"+chat.id)
            session = item; posts = []; problem = nil
            var ids = item.strings("pendingPostIds")
            let waiting = item.text("waitingPostId")
            if !waiting.isEmpty && !ids.contains(waiting) { ids.append(waiting) }
            for id in ids where UUID(uuidString:id) != nil {
                let p = try await workspace.api.call("/api/reach/posts/"+id).object("post")
                if p.id == id { posts.append(p) }
            }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}
