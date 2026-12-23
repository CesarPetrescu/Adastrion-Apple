// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ConversationView: View {
    @Bindable var workspace: Workspace
    let chat: Record
    @State private var chatTools = false
    @State private var inspector = false
    @State private var editingAgent: String?
    @State private var liveChat: String?
    @State private var liveModes: [LiveMode] = []
    @State private var calling: LiveMode?
    @State private var settings = false
    @State private var finding = false
    @State private var query = ""
    @State private var matchID: String?
    @State private var follow = true
    @State private var preview: DraftFile?
    @State private var choice: String?
    private var draft: PromptDraft { workspace.drafts[chat.id] ?? PromptDraft() }
    private var execution: Record { chat.execution }
    private var holder: Record { execution.object("controller") }
    private var mine: Bool { workspace.controller.owns(holder) }
    private var available: Bool { !chat.managed && workspace.canControl(chat) }
    private var running: Bool { workspace.timeline.running || chat.text("status") == "running" }
    private var stale: Bool { chat.isCode && !draft.empty && draft.revision != execution.number("controllerRevision") }

    var body: some View {
        VStack(spacing:0) {
            if chat.isCode { codeBar }
            if let state = workspace.link.label(connected: workspace.connected) {
                Label(state, systemImage: workspace.link.online ? "arrow.triangle.2.circlepath" : "wifi.slash")
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("connection-state")
            }
            if !workspace.status.isEmpty { Text(workspace.status).font(.caption).padding(6) }
            transcript
            if !chat.managed && !chat.archived {
                QueueReviewButton(workspace: workspace, chat: chat, commands: workspace.timeline.deliveries) {
                    await workspace.load(chat.id)
                }
            }
            Divider()
            if let question = workspace.timeline.questions.first, available {
                QuestionView(workspace:workspace,chat:chat,question:question).id(question.id)
            } else if available && (holder.id.isEmpty || mine) {
                composer
            } else {
                VStack(spacing:6) {
                    Text(readOnlyReason).font(.callout).multilineTextAlignment(.center)
                    Link("Open in Adastrion on the web", destination: workspace.api.origin.url.appendingPathComponent("c").appendingPathComponent(chat.id))
                }.padding()
            }
        }
        .navigationTitle(chat.title)
        .onChange(of: running) { _, started in if started { editingAgent = nil } }
        .onChange(of: workspace.connected) { _, online in if !online { editingAgent = nil } }
        .task(id: workspace.connected && available && !chat.isCode ? chat.id : nil) {
            liveChat = nil
            guard workspace.connected, available, !chat.isCode else { return }
            let status = try? await workspace.api.call("/api/voice/status")
            guard !Task.isCancelled, let status else { return }
            liveModes = LiveMode.offered(status)
            liveChat = liveModes.isEmpty ? nil : chat.id
        }
        .task(id: editingAgent == chat.id && !draft.empty && available && !running && workspace.connected && chat.mayPrepareAgent ? chat.id : nil) {
            guard editingAgent == chat.id, !draft.empty, available, !running, workspace.connected, chat.mayPrepareAgent else { return }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                try Task.checkCancellation()
                // Words and attachments remain local until Send.
                _ = try await workspace.api.call("/api/chats/\(chat.id)/prepare","POST",[:])
            } catch { /* Send can still start a cold Agent. */ }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $calling, onDismiss: { Task { await workspace.load(chat.id) } }) { mode in
            LiveVoiceView(api: workspace.api, chatID: chat.id, mode: mode, videoElsewhere: !mode.video && liveModes.contains(where: \.video),
                          available: liveChat == chat.id && available && workspace.connected)
                .id(chat.id)
        }
        #endif
        .toolbar {
            if running && available {
                Button("Stop",systemImage:"stop.circle") { Task { await workspace.action(chat,"abort") } }
                    .disabled(workspace.busy)
            }
            if chat.isCode {
                Button("Files and changes",systemImage:"doc.text.magnifyingglass") { inspector = true }
            }
            Menu {
                Text(chat.text("model"))
                Text(chat.text("harness").uppercased())
                if liveChat == chat.id && workspace.connected && available && !chat.isCode {
                    #if os(iOS)
                    ForEach(liveModes) { mode in Button(mode.title, systemImage: mode.symbol) { calling = mode } }
                    #else
                    Link("Open chat for Live voice on the web", destination: workspace.api.origin.url.appendingPathComponent("c").appendingPathComponent(chat.id))
                    #endif
                }
                if available { Button("Chat settings") { settings = true } }
                ShareLink(item:workspace.api.origin.url.appendingPathComponent("c").appendingPathComponent(chat.id)) {
                    Label("Share conversation link",systemImage:"square.and.arrow.up")
                }
                if chat.isCode || chat.text("mode") == "agent" {
                    Button("Files and transfers",systemImage:"folder") { workspace.transfersOpen = chat.id }
                }
                Button("Chat tools and workers") { chatTools = true }
                Button(chat.isCode ? "Full Code session" : "Workspace, goals and tools") { workspace.toolsOpen = chat.id }
                Button("Find in conversation",systemImage:"magnifyingglass") { finding = true; follow = false }
                Button("Reload conversation") { Task { await workspace.load(chat.id) } }
                Toggle("Follow new messages",isOn:$follow)
            } label: { Label("Chat actions",systemImage:"ellipsis.circle") }
                // A shared call leaves the chat in reach, and a second sheet would wait behind it.
                .disabled(calling != nil)
        }
        .sheet(isPresented:$chatTools) { ChatToolsView(workspace:workspace,chat:chat) }
        .sheet(isPresented:Binding(get:{ workspace.toolsOpen == chat.id },set:{ workspace.toolsOpen = $0 ? chat.id : nil }),
               onDismiss:{ Task { await workspace.load(chat.id) } }) { ChatWorkspaceView(workspace:workspace,chat:chat) }
        .sheet(isPresented:Binding(get:{ workspace.transfersOpen == chat.id },set:{ workspace.transfersOpen = $0 ? chat.id : nil })) {
            NavigationStack { TransfersView(workspace:workspace,chat:chat) }
                #if os(macOS)
                .frame(minWidth:540,minHeight:520)
                #endif
        }
        .sheet(isPresented:$inspector) {
            NavigationStack { FileInspector(workspace:workspace,chat:chat) }
                #if os(macOS)
                .frame(minWidth:540,minHeight:520)
                #endif
        }
        .sheet(isPresented:$settings) {
            NavigationStack {
                ChatForm(workspace:workspace,projectID:chat.text("projectId"),chat:chat,createProject:false) { response in
                    if let response { workspace.update(response) }
                    settings = false
                }
            }
            #if os(macOS)
            .frame(width:500,height:470)
            #endif
        }
        .confirmationDialog("Use this choice?",isPresented:Binding(get:{choice != nil},set:{ if !$0 { choice = nil } }),presenting:choice) { value in
            Button("Append") { workspace.queueDraft(chat,text:value) }
            Button("Replace") { workspace.queueDraft(chat,text:value,replace:!holding) }
            Button("Cancel",role:.cancel) {}
        } message: { value in Text(value) }
        .sheet(item:$preview) { item in
            VStack {
                ImagePreview(data:item.data)
                Button("Done") { preview = nil }.padding()
            }
            #if os(macOS)
            .frame(width:600,height:500)
            #endif
        }
    }

    /// A generated choice fills an empty composer and asks before changing typed text. While new content is held
    /// (a message is being delivered or unresolved) it is added to what waits, never replacing it, so the pending
    /// message keeps its client id and a held share stays.
    private func choose(_ value: String) {
        if holding || draft.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            workspace.queueDraft(chat,text:value)
        } else { choice = value }
    }
    private var holding: Bool { draft.holds(pending:workspace.sending.contains(chat.id)) }

    private var readOnlyReason: String {
        if chat.managed { return "This conversation is managed by its task." }
        if chat.archived { return "Archived Code session" }
        if !workspace.link.online { return "This device is offline. Reconnect to continue." }
        if workspace.device(chat)?.flag("online") != true { return "Computer offline. Reconnect it to continue." }
        if workspace.folder(chat)?.flag("appControl") != true { return "Turn on App control in this folder on the computer." }
        if !workspace.controller.supports(workspace.device(chat)) { return "Apple control requires an updated server and Code companion." }
        if !holder.id.isEmpty && !mine { return "Take control to send a message." }
        return "Waiting for the Code session to reconnect."
    }

    private var codeBar: some View {
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text([workspace.device(chat)?.text("name"), workspace.folder(chat)?.text("name")].compactMap{$0}.joined(separator:" / "))
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                HStack {
                    Text(execution.text("connection","Unknown").capitalized)
                    Text(mine ? "You have control" : holder.id.isEmpty ? "No controller" : "\(holder.text("kind").capitalized) has control")
                }.font(.caption).foregroundStyle(.secondary)
                if execution.flag("stopUnconfirmed") { Text("Stop unconfirmed. Work may still be running.").foregroundStyle(.orange) }
                if let ahead = execution.object("queue").number("ahead") { Text("Queued · \(ahead) ahead") }
            }
            Spacer()
            if available {
                Button(mine ? "Return control" : "Take control") { Task { await workspace.control(chat,take:!mine) } }
                    .buttonStyle(.bordered).disabled(workspace.busy)
            }
        }.padding(12).background(.bar)
    }

    @ViewBuilder private var transcript: some View {
        if finding { findBar }
        TranscriptScroll(follow: $follow, live: running, matchID: matchID) {
            LazyVStack(alignment:.leading,spacing:20) {
                if workspace.timeline.before != nil {
                    Button("Load earlier messages") { Task { follow = false; await workspace.load(chat.id,older:true) } }
                        .disabled(workspace.historyLoading)
                }
                if workspace.historyLoading { ProgressView() }
                let posts = workspace.timeline.posts
                if posts.isEmpty && !workspace.historyLoading {
                    if workspace.historyFailed {
                        ContentUnavailableView {
                            Label("Messages didn't load",systemImage:"wifi.slash")
                        } description: { Text("Check your connection, then try again.") } actions: {
                            Button("Try again") { Task { await workspace.load(chat.id) } }
                        }
                    } else {
                        ContentUnavailableView("Start the conversation",systemImage:"bubble.left.and.bubble.right",
                            description:Text(chat.text("model")))
                    }
                }
                ForEach(posts) { post in
                    PostView(api:workspace.api,post:post,chatID:chat.id) { choose($0) }
                        .background(matchID == post.id ? Color.yellow.opacity(0.18) : Color.clear)
                        .id(post.id)
                }
                if running {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(workspace.timeline.activity.isEmpty ? "Working…" : workspace.timeline.activity.capitalized).lineLimit(1)
                    }.foregroundStyle(.secondary)
                }
                if !chat.text("lastError").isEmpty { Text(chat.text("lastError")).foregroundStyle(.red) }
            }
            .frame(maxWidth:780,alignment:.leading).padding(18).frame(maxWidth:.infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var findBar: some View {
        let matches = workspace.timeline.matches(query)
        let position = matchID.flatMap { matches.firstIndex(of:$0) }
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                TextField("Find in loaded messages",text:$query).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().onSubmit { move(1,in:matches) }
                if !query.isEmpty { Text("\(position.map { $0 + 1 } ?? 0)/\(matches.count)").font(.caption.monospacedDigit()) }
                Button("Previous",systemImage:"chevron.up") { move(-1,in:matches) }.disabled(matches.isEmpty)
                Button("Next",systemImage:"chevron.down") { move(1,in:matches) }.disabled(matches.isEmpty)
                Button("Close search",systemImage:"xmark.circle") { finding = false; query = ""; matchID = nil }
            }.labelStyle(.iconOnly)
            if workspace.timeline.before != nil {
                Button("Search earlier messages") { Task { await workspace.load(chat.id,older:true) } }
                    .font(.caption).disabled(workspace.historyLoading)
            }
        }
        .padding(10)
        .onChange(of:query) { matchID = matches.last }
        .onChange(of:matches) {
            if !matches.contains(matchID ?? "") { matchID = matches.last }
        }
    }

    private func move(_ step: Int, in matches: [String]) {
        guard !matches.isEmpty else { return }
        let current = matchID.flatMap { matches.firstIndex(of:$0) } ?? 0
        matchID = matches[(current + step + matches.count) % matches.count]
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:8) {
            if stale {
                Button("Control changed · Review and keep this draft") {
                    workspace.drafts[chat.id]?.review(revision:execution.number("controllerRevision"))
                }
            }
            if running {
                Picker("Delivery",selection:Binding(get:{draft.followUp},set:{ value in workspace.edit(chat) { $0.followUp = value } })) {
                    Text("Steer now").tag(false)
                    Text("Follow up").tag(true)
                }.pickerStyle(.segmented)
            }
            if !draft.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.files) { file in
                            HStack {
                                if file.image {
                                    Button { preview = file } label: { ImagePreview(data:file.data).frame(width:64,height:56) }
                                        .buttonStyle(.plain)
                                } else { Label(file.name,systemImage:"doc").lineLimit(1) }
                                Button { workspace.edit(chat) { $0.files.removeAll { $0.id == file.id } } }
                                    label: { Image(systemName:"xmark.circle.fill").frame(width:28,height:36) }
                                    .accessibilityLabel("Remove \(file.name)")
                            }.padding(5).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
                        }
                    }
                }
            }
            HStack(alignment:.bottom, spacing:6) {
                AttachmentButton(workspace:workspace,chat:chat).disabled(calling != nil)
                let editor = workspace.composerEpoch[chat.id, default: 0]
                TextField("Message",text:Binding(get:{draft.text}, set:{ text in
                    workspace.typeMessage(text, in: chat, editor: editor)
                    editingAgent = !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !running && workspace.connected ? chat.id : nil
                }),axis:.vertical)
                    .id(editor)
                    .lineLimit(1...6).textFieldStyle(.plain).padding(12)
                    .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:15))
                Button {
                    Task { await workspace.send(chat) }
                } label: { Image(systemName:"arrow.up.circle.fill").font(.system(size:32)).frame(width:44,height:44) }
                    .keyboardShortcut(.return,modifiers:.command)
                    .buttonStyle(.borderless).accessibilityLabel("Send")
                    .disabled(draft.empty || stale || draft.conflict || !draft.unreadable.isEmpty || !workspace.connected)
            }
            if workspace.sending.contains(chat.id) { ProgressView("Sending…").controlSize(.small) }
            else if draft.conflict {
                HStack {
                    Text("This message was changed after it may have been sent.").font(.caption)
                    Button("Send as new") { Task { await workspace.sendAsNew(chat) } }.font(.caption)
                }
            }
            else if draft.attempt != nil { Text("Not confirmed yet. Send retries it; editing makes it a new message.").font(.caption).foregroundStyle(.secondary) }
            if draft.holding {
                Label("Added after this message is delivered: " + (draft.heldText.isEmpty ? "shared files" : draft.heldText),systemImage:"tray")
                    .font(.caption).lineLimit(2).foregroundStyle(.secondary)
            }
            if !draft.unreadable.isEmpty {
                HStack {
                    Label("Can't read \(draft.unreadable.joined(separator:", ")) on this device yet. Send waits for it.",
                          systemImage:"exclamationmark.triangle").font(.caption).lineLimit(2)
                    Button("Remove") { workspace.removeUnreadable(chat) }.font(.caption)
                }.accessibilityIdentifier("unreadable-files")
            }
        }
        .disabled(workspace.sending.contains(chat.id))
        .frame(maxWidth:780).padding(12)
    }
}

private struct QuestionView: View {
    var workspace: Workspace
    let chat: Record
    let question: Record
    @State private var answer = ""
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                Text(question.text("title","Question")).font(.headline)
                if !question.text("message").isEmpty { Text(question.text("message")) }
                if question.object("supervision").text("state") == "supervisor" {
                    Button("Answer myself") { Task { await workspace.action(chat,"questions/\(question.id)/take") } }
                } else {
                    switch question.text("method") {
                    case "confirm":
                        HStack {
                            Button("Yes") { respond(["confirmed":true]) }
                            Button("No") { respond(["confirmed":false]) }
                        }
                    case "select":
                        ForEach(question.strings("options"),id:\.self) { option in
                            Button(option) { respond(["value":option]) }
                        }
                    default:
                        TextField(question.text("placeholder","Your answer"),text:$answer,axis:.vertical)
                            .textFieldStyle(.roundedBorder)
                        Button("Submit") { respond(["value":answer]) }.disabled(answer.isEmpty)
                    }
                    Button("Cancel question") { respond(["cancelled":true]) }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding()
        }.frame(maxHeight:230).buttonStyle(.bordered).disabled(workspace.busy)
        .onAppear { answer = question.text("prefill") }
    }

    private func respond(_ values: [String:Any]) {
        Task { await workspace.action(chat,"ui-response",values.merging(["id":question.id]) { a,_ in a }) }
    }
}

struct PostView: View {
    let api: CoreAPI
    let post: Post
    var chatID: String? = nil
    var choose: (String) -> Void = { _ in }
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            if !post.tool.isEmpty {
                DisclosureGroup(post.tool) {
                    Text(verbatim:post.text).font(.system(.caption,design:.monospaced))
                        .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                }.padding(10).background(.quaternary.opacity(0.4),in:RoundedRectangle(cornerRadius:10))
            } else {
                Label(post.role == "user" ? "You" : post.role == "assistant" ? "Adastrion" : post.role.capitalized,
                      systemImage:post.role == "user" ? "person" : "sparkles")
                    .foregroundStyle(post.role == "user" ? Color.secondary : Color.indigo).font(.subheadline.bold())
                ForEach(Array(post.photos.enumerated()),id:\.offset) { _,photo in
                    ConversationImage(api:api,source:photo)
                }
                ForEach(Array(post.files.enumerated()),id:\.offset) { _,name in
                    Label(name,systemImage:"doc").font(.callout).foregroundStyle(.secondary)
                }
                if !post.text.isEmpty {
                    FormattedText(text:post.text).foregroundStyle(post.failed ? Color.red : Color.primary)
                    ShareLink(item:post.text) { Label("Share",systemImage:"square.and.arrow.up").font(.caption) }
                }
                ForEach(post.visuals.indices,id:\.self) { VisualView(spec:post.visuals[$0],choose:choose).environment(\.visualSource,chatID.map { VisualSource(api:api,chat:$0) }) }
            }
        }
    }
}

private struct ConversationImage: View {
    let api: CoreAPI
    let source: String
    @State private var data: Data?
    @State private var failed = false
    var body: some View {
        Group {
            if let data { ImagePreview(data:data).frame(maxHeight:280).clipShape(RoundedRectangle(cornerRadius:12)) }
            else if failed { Label("Image unavailable",systemImage:"photo") }
            else { ProgressView() }
        }.task(id:source) {
            if source.hasPrefix("/") { data = try? await api.image(source) }
            else { data = Data(base64Encoded:source) }
            failed = data == nil
        }
    }
}

struct FormattedText: View {
    let text: String
    var body: some View { ChatBlocks(blocks: ChatBlock.parse(text)) }
}

private struct ChatBlocks: View {
    let blocks: [ChatBlock]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks.indices, id:\.self) { i in
                switch blocks[i] {
                case .title(let n, let title):
                    MathMarkdown(text:title).font(n == 1 ? .title2 : n == 2 ? .title3 : .headline)
                        .fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                case .rule: Divider().padding(.vertical,4)
                case .paragraph(let value): MathMarkdown(text:value)
                case .code(let language, let code):
                    VStack(alignment:.leading,spacing:4) {
                        if !language.isEmpty { Text(verbatim:language).font(.caption).foregroundStyle(.secondary) }
                        ScrollView(.horizontal) {
                            Text(verbatim:code).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                        }
                    }.padding(12).background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
                case .group(let marker, let content):
                    HStack(alignment:.top,spacing:8) {
                        if marker.isEmpty { Rectangle().fill(.secondary.opacity(0.5)).frame(width:3) }
                        else { Text(verbatim:marker).foregroundStyle(.secondary) }
                        ChatBlocks(blocks:content)
                    }.fixedSize(horizontal:false,vertical:true)
                case .grid(let columns, let rows):
                    ScrollView(.horizontal) {
                        Grid(horizontalSpacing:0,verticalSpacing:0) {
                            ForEach(rows.indices,id:\.self) { r in
                                GridRow {
                                    ForEach(rows[r].indices,id:\.self) { c in
                                        VStack(alignment:.leading) { MathMarkdown(text:rows[r][c]) }
                                            .fontWeight(r == 0 ? .semibold : .regular)
                                            .padding(8).frame(maxWidth:320)
                                            .gridColumnAlignment(alignment(columns, c))
                                    }
                                }.background(.secondary.opacity(r == 0 ? 0.13 : r % 2 == 0 ? 0.055 : 0))
                            }
                        }.clipShape(RoundedRectangle(cornerRadius:8))
                    }
                }
            }
        }
    }
    private func alignment(_ columns:[ChatBlock.Column], _ c:Int) -> HorizontalAlignment {
        guard columns.indices.contains(c) else { return .leading }
        switch columns[c] { case .left: return .leading; case .center: return .center; case .right: return .trailing }
    }
}

/// Shared by the transcript and Code details. The server verifies the displayed IDs again under the chat lock.
struct QueueReviewButton: View {
    let workspace: Workspace
    let chat: Record
    let commands: [Record]
    let reload: @MainActor () async -> Void
    @State private var showing = false
    @State private var decision: (title: String, message: String, request: Change)?
    @State private var busy = false
    @State private var failure: String?
    @State private var texts: [String:String] = [:]

    var body: some View {
        if let queue = HeldQueue(commands,chat:chat.id) {
            Button("Review held messages (\(queue.saved.count))") { showing = true }
                .buttonStyle(.bordered)
                .sheet(isPresented:$showing) {
                    NavigationStack {
                        List {
                            if let failure { Text(failure).foregroundStyle(.red) }
                            let offline = chat.isCode && CodeSession.connection(chat.execution) != "online"
                            if offline {
                                Text(chat.execution.text("connection") == "revoked"
                                     ? "Computer signed out. Copy your messages before starting a new session."
                                     : "Reconnect the original computer and folder to continue.")
                            }
                            Section("Interrupted") {
                                ForEach(commands.filter { queue.reviews.contains($0.id) }) { row in
                                    message(row)
                                    if row.text("kind") == "prompt" {
                                        Button("Retry after review") {
                                            do { decision = ("Retry", "The retry goes behind the saved messages. Check for actions that already ran.", try queue.retry(row)) }
                                            catch { failure = error.localizedDescription }
                                        }.disabled(offline)
                                    }
                                }
                            }
                            Section("On hold") {
                                ForEach(Array(commands.reversed()).filter { queue.saved.contains($0.id) }) { row in message(row) }
                            }
                            Button("Resume queue") {
                                decision = ("Resume queue", "Dismiss \(queue.reviews.count) interruptions and send \(queue.saved.count) saved messages in order. Interrupted work won’t be repeated.", queue.resolve(discard:false))
                            }.disabled(offline)
                            Button("Discard unsent",role:.destructive) {
                                decision = ("Discard unsent", "Discard \(queue.saved.count) unsent messages? Interrupted work will still need review.", queue.resolve(discard:true))
                            }
                        }
                        .disabled(busy)
                        .navigationTitle("Message delivery")
                        .toolbar { Button("Close") { showing = false } }
                        .onChange(of:queue) { _,_ in decision = nil }
                        .confirmationDialog("Confirm queue decision", isPresented: Binding(get:{decision != nil},set:{if !$0 {decision = nil}}), presenting:decision) { action in
                            Button(action.title,role:action.title == "Discard unsent" ? .destructive : nil) {
                                busy = true
                                Task {
                                    defer { busy = false }
                                    do { _ = try await action.request.send(using:workspace.api); showing = false }
                                    catch { failure = error.localizedDescription }
                                    await reload()
                                }
                            }
                        } message: { action in Text(action.message) }
                    }
                }
        }
    }

    private func message(_ command: Record) -> some View {
        VStack(alignment:.leading) {
            Text(command.text("source")).font(.caption).foregroundStyle(.secondary)
            Text(verbatim:texts[command.id] ?? command.text("text")).textSelection(.enabled)
            if texts[command.id] == nil {
                Button("Read full message") {
                    Task {
                        do {
                            let full = try await DeliveryAction.read.change(for:command,in:chat.id).send(using:workspace.api)
                            texts[command.id] = full.text("text")
                        } catch { failure = error.localizedDescription }
                    }
                }.buttonStyle(.borderless)
            }
        }
    }
}
