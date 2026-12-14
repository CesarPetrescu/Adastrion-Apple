// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import AdastrionClient

struct GroupConversation: View {
    let workspace: Workspace
    let project: String
    let id: String
    @Environment(\.scenePhase) private var phase
    @State private var room = Record()
    @State private var feed = GroupFeed()
    @State private var problem: String?
    @State private var page: ServerPage?
    @State private var level = ""
    @State private var busy = false
    @State private var refreshID = UUID()
    @State private var follow = true
    @State private var text = ""
    @State private var key = UUID()
    @State private var reply: Record?
    @State private var staged: Record?
    @State private var importing = false
    @State private var exporting = false
    @State private var export: ExportedFile?
    @State private var exportName = ""
    @State private var editing: Record?
    @State private var correction = ""
    @State private var confirm: GroupAction?
    @State private var question = ""
    @State private var settings = false
    @State private var thread: String?

    // ux lane hook: a kept draft (Workspace.groupDrafts, saved with the chat drafts) comes back with its request key
    init(workspace: Workspace, project: String, id: String) {
        self.workspace = workspace
        self.project = project
        self.id = id
        let kept = workspace.groupDrafts[id]
        _text = State(initialValue:kept?.text ?? "")
        _key = State(initialValue:kept.flatMap { UUID(uuidString:$0.key) } ?? UUID())
        _reply = State(initialValue:kept?.replyTo(in:id))
        _staged = State(initialValue:kept?.file)
    }

    /// The workspace settled this group's draft (a send, a staged file, a dropped reply or file): show its copy.
    private func load(_ kept: GroupDraft?) {
        guard let kept, kept.key != key.uuidString else { return }
        text = kept.text
        key = UUID(uuidString:kept.key) ?? UUID()
        reply = kept.replyTo(in:id)
        staged = kept.file
    }

    private var root: String { "/api/rooms/" + id }
    private var can: Record { room.object("can") }
    private var account: String { workspace.account.id }
    private var active: Bool { phase == .active && page == nil }
    private var latest: String? { feed.messages.last?.id }

    var body: some View {
        VStack(spacing:0) {
            if let problem { Text(problem).foregroundStyle(.red).padding(6) }
            if busy || (room.id.isEmpty && problem == nil) { ProgressView() }
            history
            Divider()
            if can.flag("post") { composer }
            else if !room.id.isEmpty { Text("Read-only group").foregroundStyle(.secondary).padding() }
        }
        .navigationTitle(room.text("title","Group chat"))
        // every composer change makes a new key
        .onChange(of:key) { workspace.groupDrafts[id] = GroupDraft(text:text,key:key.uuidString,reply:reply,staged:staged) }
        .toolbar { options }
        .task(id:active) {
            guard active else { return }
            while !Task.isCancelled {
                if !busy { await refresh() }
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
            }
        }
        .sheet(item:$page) { WebPanel(workspace:workspace,page:$0) }
        .navigationDestination(isPresented:$settings) { RoomSettingsView(workspace:workspace,project:project,id:id) }
        .navigationDestination(item:$thread) { GroupConversation(workspace:workspace,project:project,id:$0) }
        .alert("Edit message",isPresented:Binding(get:{ editing != nil },set:{ if !$0 { editing = nil } }),presenting:editing) { message in
            TextField("Message",text:$correction)
            Button("Save") { submit(.edit(message,correction)) }
            Button("Cancel",role:.cancel) {}
        }
        .confirmationDialog(question,isPresented:Binding(get:{ confirm != nil },set:{ if !$0 { confirm = nil } }),
                            titleVisibility:.visible,presenting:confirm) { action in
            Button("Confirm",role:.destructive) { submit(action) }
            Button("Cancel",role:.cancel) {}
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            perform {
                let file = try await DraftFile.importOriginal(result.get())
                load(try await workspace.stageGroupFile(file,in:id,draftKey:key.uuidString))
            }
        }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:exportName) { result in
            export = nil
            if case .failure(let error) = result { problem = error.localizedDescription }
        }
    }

    private var options: some View {
        Menu {
            Button("Threads and settings") { settings = true }.accessibilityIdentifier("group-settings")
            Button("Open on web") { page = .group(project,id) }
            Toggle("Follow new messages",isOn:$follow)
            if let seq = feed.messages.last?.number("seq"), seq > feed.read {
                Button("Mark as read") {
                    perform {
                        _ = try await workspace.api.call(root + "/read","PUT",["seq":seq])
                        await refresh()
                    }
                }
            }
            Menu("Notifications") {
                ForEach(["all","mentions","off"],id:\.self) { value in
                    Button { submit(.notifications(value)) } label: {
                        if level == value { Label(value.capitalized,systemImage:"checkmark") }
                        else { Text(value.capitalized) }
                    }
                }
            }
            Button("Refresh") { Task { await refresh() } }
            if can.flag("archive") {
                let label = room.text("archivedAt").isEmpty ? "Archive group" : "Unarchive group"
                Button(label) {
                    question = label + " for all project members?"
                    confirm = .archive
                }
            }
        } label: { Label("Group options",systemImage:"ellipsis.circle") }
        .disabled(busy)
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:16) {
                    if !room.text("topic").isEmpty { Text(room.text("topic")).foregroundStyle(.secondary) }
                    if feed.hasBefore {
                        Button("Earlier messages") {
                            follow = false
                            Task { await refresh(older:true) }
                        }
                    }
                    ForEach(feed.messages) { item in
                        messageRow(item).id(item.id)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding()
            }
            .onChange(of:latest) {
                if follow, let latest { proxy.scrollTo(latest,anchor:.bottom) }
            }
            .onChange(of:follow) {
                if follow, let latest { proxy.scrollTo(latest,anchor:.bottom) }
            }
        }
    }

    @ViewBuilder private func messageRow(_ item: Record) -> some View {
        if !item.text("deletedAt").isEmpty { Text("Message deleted").foregroundStyle(.secondary).italic() }
        else if item.text("senderKind") == "service" {
            Text(item.text("serviceCode","Group updated").replacingOccurrences(of:"_",with:" ").capitalized)
                .font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(item.text("senderName","Member")).font(.headline)
                    if item.flag("pinned") { Image(systemName:"pin.fill").accessibilityLabel("Pinned") }
                    if !item.text("editedAt").isEmpty { Text("Edited").font(.caption) }
                    Spacer()
                    actions(item)
                }
                if !item.text("replyToId").isEmpty {
                    let source = feed.messages.first { $0.id == item.text("replyToId") }
                    Label(source?.text("body","Earlier post") ?? "Earlier post",systemImage:"arrowshape.turn.up.left")
                        .font(.caption).lineLimit(2).foregroundStyle(.secondary)
                }
                if !item.text("body").isEmpty { Text(verbatim:item.text("body")).textSelection(.enabled) }
                if item.flag("unverified") { Label("Unverified result",systemImage:"exclamationmark.triangle") }
                ForEach(item.records("files")) { file in
                    Button(file.text("name","Save attachment"),systemImage:"arrow.down.doc") {
                        perform {
                            export = ExportedFile(try await workspace.api.downloadGroupFile(file,in:id))
                            exportName = (file.text("name","attachment") as NSString).lastPathComponent
                            exporting = true
                        }
                    }.disabled(busy)
                }
                if !item.object("thread").id.isEmpty {
                    Button("View thread") { thread = item.object("thread").id }
                }
            }
        }
    }

    private func actions(_ item: Record) -> some View {
        Menu {
            if can.flag("post") {
                Button("Reply") { reply = item; key = UUID() }
            }
            if can.flag("post") && room.text("kind") != "thread" && item.object("thread").id.isEmpty {
                Button("Start thread") {
                    perform { thread = try await RoomChange.thread(item).change(for:room).send(using:workspace.api).object("room").id }
                }
            }
            if can.flag("pin") { Button(item.flag("pinned") ? "Unpin" : "Pin") { submit(.pin(item)) } }
            if item.text("senderKind") == "person", item.text("senderId") == account {
                Button("Edit") { correction = item.text("body"); editing = item }
                Button("Delete",role:.destructive) {
                    question = "Delete this group message for everyone?"
                    confirm = .delete(item)
                }
            }
            if !item.text("body").isEmpty { ShareLink(item:item.text("body")) }
        } label: { Label("Message actions",systemImage:"ellipsis").labelStyle(.iconOnly) }
        .disabled(busy)
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Shared with project members · Agent mode " + room.text("effectiveMode","off"))
                .font(.caption).foregroundStyle(.secondary)
            if let reply {
                Button("Reply to " + reply.text("senderName","member") + " · Remove",systemImage:"xmark.circle") {
                    self.reply = nil; key = UUID()
                }
            }
            if let staged {
                Button(staged.text("name") + " · Remove",systemImage:"xmark.circle") { self.staged = nil; key = UUID() }
            }
            HStack(alignment:.bottom) {
                Button("Attach file",systemImage:"paperclip") { importing = true }.labelStyle(.iconOnly).disabled(staged != nil)
                TextField("Message group",text:$text,axis:.vertical).lineLimit(1...6)
                    .textFieldStyle(.roundedBorder).onChange(of:text) { key = UUID() }
                Button("Send",systemImage:"arrow.up.circle.fill") {
                    submit(.message(text,reply:reply,file:staged,key:key.uuidString))
                }.labelStyle(.iconOnly).font(.title2)
                    .disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && staged == nil)
            }
        }.padding().disabled(busy)
    }

    private func refresh(older: Bool = false) async {
        guard UUID(uuidString:id) != nil else { problem = "Invalid group chat."; return }
        let request = UUID()
        refreshID = request
        do {
            let details = try await workspace.api.call(root).object("room")
            guard details.id == id, details.text("projectId") == project else { throw CoreError("Group unavailable.") }
            let query = older ? ["before":String(feed.messages.first?.number("seq") ?? 1)] : [:]
            let batch = try await workspace.api.call(root + "/messages",query:query)
            guard request == refreshID, !Task.isCancelled else { return }
            try feed.receive(batch,in:id,older:older)
            room = details
            load(workspace.settleGroupReply(id,messages:feed.messages,complete:!feed.hasBefore))
            if level.isEmpty {
                let prefs = try await workspace.api.call(root + "/prefs").object("prefs")
                if request == refreshID { level = prefs.text("level") }
            }
        } catch {
            if request == refreshID && !Task.isCancelled {
                problem = error.localizedDescription
                if let failure = error as? CoreError, [401,403,404].contains(failure.status) {
                    load(workspace.settleGroupReply(id,messages:[],complete:false,lost:true))
                    room = Record()
                    feed = GroupFeed()
                    workspace.report(error)
                }
            }
        }
    }

    private func submit(_ action: GroupAction) {
        perform {
            if case .message(let body,let target,let file,let sent) = action {
                // the workspace settles the saved draft, even if this view has closed by then
                do { try await workspace.sendGroup(room,text:body,reply:target,file:file,key:sent) }
                catch { load(workspace.groupDrafts[id]); throw error }
                text = ""; staged = nil; reply = nil; key = UUID(); follow = true
                await refresh()
                return
            }
            let result = try await action.change(for:room,account:account).send(using:workspace.api)
            if case .notifications = action { level = result.object("prefs").text("level") }
            await refresh()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        refreshID = UUID()
        problem = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { problem = error.localizedDescription; workspace.report(error) }
        }
    }
}
