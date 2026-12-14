// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// The project Board: agent work from group chats in Offered, Queued, Working, Needs input, Review and Done.
struct BoardView: View {
    let workspace: Workspace
    let project: Record
    @Environment(\.scenePhase) private var phase
    @State private var status = Record()
    @State private var board: Record?
    @State private var rooms: [String:String] = [:]
    @State private var room = ""
    @State private var asker = ""
    @State private var open: Record?
    @State private var activity = ScreenActivity()

    var body: some View {
        List {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            if !status.fields.isEmpty && !status.flag("enabled") {
                ContentUnavailableView("Group chats are not on yet",systemImage:"rectangle.split.3x1",description:Text("An admin turns them on for this server."))
            } else if !status.fields.isEmpty && !status.flag("work") {
                ContentUnavailableView("Agents are off",systemImage:"rectangle.split.3x1",description:Text("The Board fills once an admin turns on agents in group chats."))
            } else if let board {
                let all = Board.sections(board)
                let sections = all.map { ($0.id,$0.title,$0.items.filter(shown)) }
                let queue = all.first { $0.id == "queued" }?.items ?? []
                Section {
                    if !Board.agents(board).isEmpty { Label(Board.agents(board),systemImage:"sparkles").font(.callout) }
                    filters(Board.sections(board).flatMap { $0.items })
                }
                if sections.allSatisfy({ $0.2.isEmpty }) && room.isEmpty && asker.isEmpty {
                    ContentUnavailableView("No agent work yet",systemImage:"rectangle.split.3x1",
                        description:Text("Tag @agent in a group chat of this project and the request shows up here."))
                }
                ForEach(sections.indices,id:\.self) { index in
                    let section = sections[index]
                    Section("\(section.1) · \(section.2.count)") {
                        if section.2.isEmpty { Text("Nothing here.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(section.0 == "done" ? Array(section.2.prefix(20)) : section.2) { item in
                            card(item,column:section.0,queued:queue)
                        }
                    }
                }
            } else { ProgressView() }
            Section { WebFallbackButton(workspace:workspace,page:.board(project.id)) }
        }
        .navigationTitle("Board")
        .toolbar { Button("Refresh",systemImage:"arrow.clockwise") { Task { await load() } } }
        .disabled(activity.busy)
        .refreshable { await load() }
        .task(id:phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for:.seconds(15))
            }
        }
        .sheet(item:$open) { item in
            NavigationStack { WorkItemView(workspace:workspace,item:item,room:rooms[item.text("roomId")]) { await load() } }
                #if os(macOS)
                .frame(minWidth:460,minHeight:440)
                #endif
        }
    }

    private func shown(_ item: Record) -> Bool {
        (room.isEmpty || item.text("roomId") == room) && (asker.isEmpty || item.text("requesterId") == asker)
    }

    @ViewBuilder private func filters(_ items: [Record]) -> some View {
        let people = Dictionary(items.compactMap { item -> (String,String)? in
            item.text("requesterId").isEmpty ? nil : (item.text("requesterId"),item.text("requesterName","Someone"))
        }) { a,_ in a }
        HStack {
            Picker("Chat",selection:$room) {
                Text("All chats").tag("")
                ForEach(rooms.keys.sorted { rooms[$0, default:""] < rooms[$1, default:""] },id:\.self) { id in
                    Text("#" + rooms[id, default:""]).tag(id)
                }
            }
            Picker("Asked by",selection:$asker) {
                Text("Anyone").tag("")
                ForEach(people.keys.sorted { people[$0, default:""] < people[$1, default:""] },id:\.self) { id in
                    Text(id == workspace.account.id ? people[id, default:""] + " (you)" : people[id, default:""]).tag(id)
                }
            }
        }.pickerStyle(.menu)
    }

    private func card(_ item: Record, column: String, queued: [Record]) -> some View {
        HStack(alignment:.top) {
            Button { open = item } label: {
                VStack(alignment:.leading,spacing:4) {
                    Text(item.text("title","Task")).font(.headline).lineLimit(2)
                    Text(Board.status(item)).font(.subheadline)
                        .foregroundStyle(item.text("state") == "needs_input" ? Color.orange : Color.secondary)
                    Text(details(item)).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("work-" + item.id)
            // the whole lane, not the filtered rows, so a hidden item ahead still counts
            if column == "queued", item.object("can").flag("bump"), let priority = Board.front(item,in:queued) {
                Button("Move #\(item.number("number") ?? 0) to the front",systemImage:"arrow.up") {
                    send(.front(priority),item)
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
    }

    private func details(_ item: Record) -> String {
        var parts = ["#\(item.number("number") ?? 0)"]
        if let title = rooms[item.text("roomId")] { parts.append("#" + title) }
        if !item.text("requesterName").isEmpty {
            parts.append("asked by " + (item.text("requesterId") == workspace.account.id ? "you" : item.text("requesterName")))
        }
        parts.append(item.text("profileName","Project agent"))
        parts.append(item.text("mode") == "write" ? "changes files" : "read only")
        return parts.joined(separator:" · ")
    }

    private func send(_ action: BoardAction, _ item: Record) {
        activity.run {
            _ = try await action.change(for:item).send(using:workspace.api)
            await load()
        }
    }

    private func load() async {
        do {
            status = try await workspace.api.call("/api/rooms/status")
            guard status.flag("enabled") && status.flag("work") else { return }
            board = try await workspace.api.call(try Board.path(project.id))
            let list = try await workspace.api.call("/api/projects/\(project.id)/rooms").records("rooms")
            rooms = Dictionary(list.map { ($0.id,$0.text("title")) }) { a,_ in a }
            if activity.problem != nil && !activity.busy { activity.problem = nil }
        } catch { activity.problem = error.localizedDescription }
    }
}

/// One work item: what it is, what it needs and the controls this viewer has.
struct WorkItemView: View {
    let workspace: Workspace
    @State var item: Record
    let room: String?
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var answer = ""
    @State private var activity = ScreenActivity()
    @State private var events: [Record] = []
    /// GET /api/work-items/:id's run: `transcript.chatId` (null when only its requester may watch it) and `changedFiles`.
    @State private var run = Record()
    /// The item as it was when Stop was tapped: confirming sends that record's revision.
    @State private var stopping: Record?
    private var can: Record { item.object("can") }
    private var mine: Bool { item.text("requesterId") == workspace.account.id }

    var body: some View {
        Form {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            Section {
                Text(item.text("title","Task")).font(.headline)
                LabeledContent("Status",value:Board.status(item))
                LabeledContent("Chat",value:room.map { "#" + $0 } ?? "Group chat")
                LabeledContent("Asked by",value:mine ? "You" : item.text("requesterName","Unprompted"))
                LabeledContent("Agent",value:item.text("profileName","Project agent"))
                LabeledContent("Access",value:item.text("mode") == "write" ? "May change files" : "Read only")
                if item.flag("editedAfterRequest") {
                    Text("The message was edited after the request; the agent works from the original.").font(.caption)
                }
            }
            if item.text("state") == "needs_input" { decision }
            let controls = actions
            if !controls.isEmpty {
                Section("Controls") {
                    ForEach(controls.indices,id:\.self) { index in
                        let control = controls[index]
                        Button(control.0,role:control.2) {
                            if case .stop = control.1 { stopping = item } else { send(control.1) }
                        }
                    }
                }
            }
            if !run.object("transcript").text("chatId").isEmpty {
                Section {
                    NavigationLink("Watch the run (read only)") {
                        RunTranscript(workspace:workspace,chat:run.object("transcript").text("chatId"),
                                      note:item.text("requesterId").isEmpty ? "Everyone in the project can watch this unprompted run." : "Only you can watch this run: it can hold your private answers.",
                                      files:run.strings("changedFiles"))
                    }
                }
            }
            if !events.isEmpty {
                Section("Timeline") {
                    ForEach(events.indices,id:\.self) { i in
                        let event = events[i]
                        LabeledContent(event.text("kind").replacingOccurrences(of:"_",with:" ").capitalized,
                                       value:event.text("actorName",event.text("actorKind").capitalized))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(activity.busy)
        .navigationTitle("#\(item.number("number") ?? 0)")
        .toolbar { Button("Done") { dismiss() } }
        .task { await reload() }
        .confirmationDialog("Stop #\(stopping?.number("number") ?? 0) \(stopping?.text("title","Task") ?? "")?",
                            isPresented:Binding(get:{ stopping != nil },set:{ if !$0 { stopping = nil } }),
                            titleVisibility:.visible,presenting:stopping) { target in
            Button("Stop this work",role:.destructive) { send(.stop,target) }
        } message: { _ in Text("The agent stops now and this work ends.") }
    }

    @ViewBuilder private var decision: some View {
        Section(mine ? "Needs your answer" : "Waiting on " + item.text("requesterName","the requester")) {
            if !item.text("question").isEmpty { Text(item.text("question")) }
            if mine && can.flag("answer") {
                ForEach(item.strings("questionChoices"),id:\.self) { choice in
                    Button(choice) { send(.answer(choice)) }
                }
                TextField("Your answer",text:$answer,axis:.vertical).lineLimit(2...6)
                Button("Reply & continue") { send(.answer(answer)) }.disabled(answer.trimmingCharacters(in:.whitespaces).isEmpty)
                Text("Only you see this question and your answer.").font(.caption).foregroundStyle(.secondary)
            }
            if mine && can.flag("allowWrite") {
                Button("Allow changes") { send(.allowChanges) }
                Button("Keep read only") { send(.keepReadOnly) }
            }
            if mine && can.flag("continue") { Button("Continue") { send(.proceed) } }
        }
    }

    private var actions: [(String, BoardAction, ButtonRole?)] {
        var list: [(String, BoardAction, ButtonRole?)] = []
        if can.flag("accept") { list.append(("Start",.start,nil)) }
        if can.flag("dismiss") { list.append(("Dismiss",.dismiss,nil)) }
        if can.flag("retry") { list.append(("Retry",.retry,nil)) }
        if can.flag("askToStop") { list.append(("Ask to stop",.askToStop,nil)) }
        if can.flag("notHelpful") { list.append(("Not helpful",.notHelpful,nil)) }
        if can.flag("stop") { list.append(("Stop",.stop,.destructive)) }
        return list
    }

    private func send(_ action: BoardAction, _ target: Record? = nil) {
        activity.run {
            let reply = try await action.change(for:target ?? item).send(using:workspace.api)
            answer = ""
            if !reply.object("item").id.isEmpty { item = reply.object("item") }
            await reload()
            await changed()
        }
    }

    private func reload() async {
        do {
            let view = try await workspace.api.call("/api/work-items/" + item.id)
            if !view.object("item").id.isEmpty { item = view.object("item") }
            run = view
            events = Array(view.records("events").filter { !$0.flag("private") }.suffix(30).reversed())
        } catch { activity.problem = error.localizedDescription }
    }
}
