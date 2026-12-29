// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

private enum Sheet: Identifiable {
    case create(String?), computers, modify(Record), newProject, preferences, projects, manage(Record), library, team, tools, link(String), inbox, temporary
    var id: String {
        switch self {
        case .link: "link"
        case .inbox: "inbox"
        case .temporary: "temporary"
        case .tools: "tools"
        case .team: "team"
        case .library: "library"
        case .projects: "projects"
        case .manage(let project): "manage-" + project.id
        case .preferences: "preferences"
        case .create: "create"
        case .newProject: "project"
        case .computers: "computers"
        case .modify: "modify"
        }
    }
}

struct ClientView: View {
    @Bindable var workspace: Workspace
    @Binding var incoming: URL?
    let logout: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var sheet: Sheet?
    @State private var deletion: Record?
    @State private var project: String?
    @State private var deviceFilter: String?
    @State private var logoutPrompt = false
    @State private var projectsOpen = false
    private var projectsKey: String { "sidebar.projects." + workspace.api.origin.url.absoluteString + "." + workspace.account.id }
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    private var rows: [Record] {
        let term = workspace.query
        return workspace.chats.filter { chat in
            if !term.isEmpty && !workspace.hits.contains(chat.id) &&
                ![chat.title,chat.text("lastMessage"),workspace.device(chat)?.text("name") ?? "",
                  workspace.folder(chat)?.text("name") ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(term) }) { return false }
            if let project, chat.text("projectId") != project { return false }
            if let deviceFilter, chat.execution.text("deviceId") != deviceFilter { return false }
            if chat.archived { return workspace.filter == "Archived" }
            switch workspace.filter {
            case "Archived": return false
            case "Code": return chat.isCode
            case "Running": return chat.text("status") == "running"
            case "Needs you": return chat.text("status") == "needs_input"
            case "Unread": return chat.flag("unread")
            case "Failed": return chat.text("status") == "error"
            default: return true
            }
        }.sorted { a, b in
            if a.flag("pinned") != b.flag("pinned") { return a.flag("pinned") }
            return a.text("lastMessageAt",a.text("updatedAt")) > b.text("lastMessageAt",b.text("updatedAt"))
        }
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            sidebar
                .navigationTitle("Adastrion")
                .navigationSplitViewColumnWidth(min: 245, ideal: 300, max: 410)
                .toolbar {
                    ToolbarItem {
                        Menu {
                            Text(workspace.account.text("email"))
                            Text(workspace.api.origin.url.absoluteString)
                            Button("Open link", systemImage:"link") { sheet = .link("") }
                            Button("Account settings", systemImage: "gearshape") { sheet = .preferences }
                            Button("Refresh", systemImage: "arrow.clockwise") { Task { await workspace.refresh() } }
                            Button("New project", systemImage: "folder.badge.plus") { sheet = .newProject }
                            Button("Manage projects", systemImage: "person.2") { sheet = .projects }
                            Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { logoutPrompt = true }
                        } label: { Label("Account", systemImage:"person.crop.circle") }
                    }
                    ToolbarItem {
                        Button { sheet = .create(project) } label: { Label("New conversation",systemImage:"square.and.pencil") }
                            .keyboardShortcut("n",modifiers:[.command,.shift])
                    }
                }
        } detail: {
            if let chat = workspace.current {
                ConversationView(workspace: workspace, chat: chat)
                    .id(chat.id)
            } else {
                ContentUnavailableView("Choose a chat", systemImage: "bubble.left.and.bubble.right",
                    description: Text("Continue a conversation or start one from the sidebar."))
            }
        }
        .safeAreaInset(edge:.top) { noticeBar }
        .task(id:workspace.noticeID) {
            guard workspace.notice != nil else { return }
            try? await Task.sleep(for:.seconds(8))
            if !Task.isCancelled { workspace.notice = nil }
        }
        // A new network path (back online, Wi-Fi to cellular) reloads the index and restarts the socket,
        // which reloads the open chat's history and run snapshot and retries an interrupted send.
        .task { for await (usable, kinds) in pathUpdates() { workspace.link.update(satisfied: usable, interfaces: kinds) } }
        .task(id: "\(phase)\(workspace.link.generation)") {
            if phase == .active { await workspace.refresh() }
            else if phase == .inactive { workspace.flushDrafts() }
        }
        .task(id: [workspace.selected ?? "",workspace.watchedDevice ?? "",phase == .active ? "on" : "off","\(workspace.link.generation)"]) {
            if phase == .active { await workspace.follow(workspace.selected, watching: workspace.watchedDevice) }
        }
        .onChange(of:incoming,initial:true) { showLinkIfReady() }
        .onChange(of:sheet?.id) { showLinkIfReady() }
        .task(id: workspace.query) { await workspace.search() }
        .modifier(HandoffRoutes(workspace:workspace,modal:sheet != nil || covered,open:finish) { sheet = .inbox })
        .sheet(item: $sheet) { item in
            NavigationStack {
                switch item {
                case .team: TeamView(workspace:workspace,finish:finish)
                case .inbox: TeamView(workspace:workspace,finish:finish,panel:1)
                case .link(let address): LinkView(workspace:workspace,finish:finish,address:address)
                case .tools: ToolsView(workspace:workspace)
                case .library: LibraryView(workspace:workspace,place:LibraryLocation(),title:"My files")
                case .projects: ProjectsView(workspace: workspace)
                case .manage(let group): ProjectEditor(workspace: workspace, group: group)
                case .preferences: PreferencesView(workspace: workspace)
                case .create(let projectID):
                    ChatForm(workspace: workspace, projectID: projectID, chat: nil, createProject: false, done: finish, temporary: { sheet = .temporary })
                case .temporary: TemporaryView(workspace: workspace)
                case .modify(let chat):
                    ChatForm(workspace: workspace, projectID: chat.text("projectId"), chat: chat, createProject: false, done: finish)
                case .newProject:
                    ChatForm(workspace: workspace, projectID: nil, chat: nil, createProject: true, done: finish)
                case .computers:
                    ComputersView(workspace:workspace, done:finish) { device in
                        sheet = nil
                        project = nil
                        deviceFilter = device
                        workspace.filter = "Code"
                        workspace.query = ""
                    }
                }
            }
            .environment(\.closeSheet) { sheet = nil; column = .detail }
            #if os(macOS)
            .frame(width: 540, height: 525)
            #endif
        }
        .alert("Sign out of this account?", isPresented:$logoutPrompt) {
            Button("Sign out",role:.destructive,action:logout)
            Button("Cancel", role:.cancel) {}
        } message: { Text("Local drafts will be cleared. Connected computers stay signed in.") }
        .alert("Delete conversation?", isPresented: Binding(get:{ deletion != nil },set:{ if !$0 { deletion = nil } }), presenting:deletion) { row in
            Button("Delete",role:.destructive) { Task { await workspace.delete(row) } }
            Button("Cancel",role:.cancel) {}
        } message: { row in Text("Delete “\(row.title)” and any workspace files owned by this chat? This cannot be undone.") }
        .alert("Adastrion",isPresented:Binding(get:{workspace.error != nil}, set:{ if !$0 { workspace.error = nil } })) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    @ViewBuilder private var noticeBar: some View {
        if let message = workspace.notice, let id = workspace.noticeChat,
           let chat = workspace.chats.first(where: { $0.id == id }) {
            HStack {
                Button {
                    workspace.notice = nil
                    finish(chat)
                } label: {
                    Label {
                        VStack(alignment:.leading) {
                            Text(message.rawValue)
                            Text(chat.text("title","Untitled chat")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } icon: { Image(systemName:"bell") }
                }
                Spacer()
                Button("Dismiss",systemImage:"xmark") { workspace.notice = nil }.labelStyle(.iconOnly)
            }.font(.callout).padding().background(.bar)
        }
    }

    /// The open chat's Files and transfers or Workspace and tools sheet can hold an unsaved text editor: navigation waits.
    private var covered: Bool {
        workspace.selected != nil && [workspace.transfersOpen, workspace.toolsOpen].contains(workspace.selected)
    }

    private func showLinkIfReady() {
        guard sheet == nil, let url = incoming else { return }
        incoming = nil
        do {
            _ = try ChatLink(url.absoluteString,origin:workspace.api.origin)
            sheet = .link(url.absoluteString)
        } catch { workspace.report(error) }
    }

    private func finish(_ row: Record?) {
        sheet = nil
        guard let row else { return }
        deviceFilter = nil
        workspace.filter = "All"
        if row.fields["name"] != nil, row.fields["mode"] == nil {
            project = row.id
            if !workspace.projects.contains(where: { $0.id == row.id }) { workspace.projects.append(row) }
        } else {
            project = nil
            workspace.open(row)
            column = .detail
        }
    }

    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private func shortcut(_ label: String, _ symbol: String, _ id: String, dot: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            let large = dynamicTypeSize.isAccessibilitySize
            let layout = large ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(spacing:4))
            layout {
                Image(systemName:symbol).font(.body.weight(.medium)).frame(minHeight:20)
                    .overlay(alignment:.topTrailing) {
                        if dot { Circle().fill(.green).frame(width:7,height:7).offset(x:5,y:-2) }
                    }
                    .accessibilityHidden(true)
                Text(label).font(large ? .body : .caption2.weight(.medium))
                    .lineLimit(large ? nil : 1).minimumScaleFactor(0.75)
            }.frame(maxWidth:.infinity,minHeight:44,alignment:large ? .leading : .center).contentShape(Rectangle())
        }.accessibilityIdentifier(id)
    }
    #endif

    private var filtered: Bool { project != nil || deviceFilter != nil || workspace.filter != "All" }
    private var scope: String {
        if let name = workspace.projects.first(where: { $0.id == project })?.text("name") { return name }
        if let name = workspace.devices.first(where: { $0.id == deviceFilter })?.text("name") { return name }
        return workspace.filter == "All" ? "Conversations" : workspace.filter
    }
    private func showAll() { project = nil; deviceFilter = nil; workspace.filter = "All"; workspace.query = "" }

    /// iPhone: compact shortcuts, then recent conversations, then projects. Mac keeps projects above them.
    private var sidebar: some View {
        List(selection: $workspace.selected) {
            shortcuts
            #if os(iOS)
            conversations
            projectsSection
            #else
            projectsSection
            conversations
            #endif
        }
        .searchable(text:$workspace.query,prompt:"Search chats")
        .refreshable { await workspace.refresh() }
        .onAppear {
            #if os(iOS)
            let open = false
            #else
            let open = true
            #endif
            projectsOpen = UserDefaults.standard.object(forKey:projectsKey) as? Bool ?? open
        }
    }

    @ViewBuilder private var shortcuts: some View {
        let online = workspace.devices.filter { $0.flag("online") }.count
        #if os(iOS)
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing:2))
        layout {
            shortcut("Team","person.2","open-team") { sheet = .team }
                .accessibilityLabel("Team and Inbox")
            shortcut("Tools","square.grid.2x2","open-tools") { sheet = .tools }
            shortcut("Files","folder","open-files") { sheet = .library }
                .accessibilityLabel("My files")
            if workspace.codeEnabled {
                shortcut("Code","chevron.left.forwardslash.chevron.right","open-code") {
                    deviceFilter = nil; project = nil; workspace.filter = "Code"
                }
                shortcut("Computers","desktopcomputer","open-computers",dot:online > 0) { sheet = .computers }
                    .accessibilityValue("\(online) online")
            }
        }.buttonStyle(.borderless)
        #else
        Section {
            Button(action:showAll) { Label("All chats",systemImage:"bubble.left.and.bubble.right") }
            Button("Team and Inbox",systemImage:"person.2") { sheet = .team }
                .accessibilityIdentifier("open-team")
            Button("Tools",systemImage:"square.grid.2x2") { sheet = .tools }
                .accessibilityIdentifier("open-tools")
            Button("My files",systemImage:"folder") { sheet = .library }
                .accessibilityIdentifier("open-files")
            if workspace.codeEnabled {
                Button { deviceFilter = nil; project = nil; workspace.filter = "Code" } label: {
                    Label("Code", systemImage:"chevron.left.forwardslash.chevron.right")
                }
                Button { sheet = .computers } label: {
                    Label("Computers", systemImage:"desktopcomputer")
                    Spacer()
                    Text("\(online) online").foregroundStyle(.secondary).font(.caption)
                }
                #if os(macOS)
                Button { openWindow(id: "this-mac") } label: { Label("This Mac", systemImage: "laptopcomputer") }
                #endif
            }
        }
        #endif
    }

    // macOS reads a sidebar header as one static text, so its controls stay in rows there.
    #if os(macOS)
    private var projectsSection: some View {
        Section("Projects",isExpanded:Binding(get:{ projectsOpen }, set:{
            projectsOpen = $0
            UserDefaults.standard.set($0, forKey:projectsKey)
        })) {
            projectRows
            Button("New project",systemImage:"folder.badge.plus") { sheet = .newProject }
            Button("Manage projects",systemImage:"person.2") { sheet = .projects }
                .accessibilityIdentifier("open-projects")
        }
    }
    #else
    private var projectsSection: some View {
        Section {
            if projectsOpen { projectRows }
        } header: {
            HStack(spacing:14) {
                Button {
                    projectsOpen.toggle()
                    UserDefaults.standard.set(projectsOpen, forKey:projectsKey)
                } label: {
                    HStack(spacing:6) {
                        Image(systemName:projectsOpen ? "chevron.down" : "chevron.right").font(.caption.weight(.bold))
                        Text("Projects")
                        if !projectsOpen && !workspace.projects.isEmpty {
                            Text("\(workspace.projects.count)").foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }
                .accessibilityIdentifier("toggle-projects")
                .accessibilityValue(projectsOpen ? "Expanded" : "Collapsed")
                Spacer()
                Button("Manage projects",systemImage:"person.2") { sheet = .projects }
                    .accessibilityIdentifier("open-projects")
                Button("New project",systemImage:"plus") { sheet = .newProject }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).textCase(nil)
        }
    }
    #endif

    @ViewBuilder private var projectRows: some View {
        ForEach(workspace.projects) { group in
            Button {
                project = group.id
                deviceFilter = nil; workspace.filter = "All"; workspace.query = ""
            } label: {
                Label(group.text("name"),systemImage:project == group.id ? "folder.fill" : "folder")
                Spacer()
                if project == group.id { Image(systemName:"checkmark") }
            }
            .accessibilityIdentifier("filter-project-" + group.id)
            .contextMenu {
                Button("New conversation here") { sheet = .create(group.id) }
                Button("Project settings") { sheet = .manage(group) }
            }
        }
        if workspace.projects.isEmpty { Text("No projects yet").foregroundStyle(.secondary) }
    }

    private var filterPicker: some View {
        Picker("Show",selection:$workspace.filter) {
            ForEach(["All","Running","Needs you","Unread","Failed","Code","Archived"],id:\.self) { Text($0).tag($0) }
        }
    }

    private var conversations: some View {
        Section {
            #if os(macOS)
            filterPicker.pickerStyle(.menu)
            #endif
            if workspace.loading { ProgressView() }
            else if rows.isEmpty { Text("No matching conversations").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                NavigationLink(value:row.id) {
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:6) {
                            if row.flag("pinned") { Image(systemName:"pin.fill").font(.caption2) }
                            if row.flag("unread") { Circle().fill(Color.indigo).frame(width:7,height:7).accessibilityLabel("Unread") }
                            Text(row.title).fontWeight(.medium).lineLimit(2)
                        }
                        HStack(spacing:5) {
                            Image(systemName: row.isCode ? "terminal" : row.text("mode") == "agent" ? "sparkles" : "bubble.left")
                            if let draft = workspace.drafts[row.id], !draft.empty {
                                Text("Draft").foregroundStyle(.orange)
                            }
                            Text(row.isCode ? workspace.folder(row)?.text("name") ?? "Code" : row.text("model","Chat")).lineLimit(1)
                            Spacer()
                            if row.text("status") != "idle" { Text(row.text("status").replacingOccurrences(of:"needs_input",with:"Needs you")) }
                        }.foregroundStyle(.secondary).font(.caption)
                    }.padding(.vertical,4)
                }
                .accessibilityIdentifier("open-chat-" + row.id)
                .contextMenu {
                    if !row.managed && workspace.canControl(row) {
                        Button(row.flag("pinned") ? "Unpin" : "Pin") { Task { await workspace.modify(row, fields:["pinned":!row.flag("pinned")]) } }
                        Button("Chat settings") { sheet = .modify(row) }
                    }
                    if row.isCode && !row.managed && workspace.codeEnabled {
                        Button(row.archived ? "Unarchive" : "Archive") { Task { await workspace.toggleArchive(row) } }
                    }
                    if !row.isCode && !row.managed { Button("Delete",role:.destructive) { deletion = row } }
                }
            }
        } header: {
            #if os(macOS)
            HStack {
                Text(scope).lineLimit(1)
                Spacer()
                if let state = workspace.link.label(connected: workspace.connected) { Text(state) }
            }
            #else
            HStack(spacing:10) {
                Text(scope).lineLimit(1)
                if filtered {
                    Button("Show all chats",systemImage:"xmark.circle.fill",action:showAll)
                        .accessibilityIdentifier("clear-filter")
                }
                Spacer()
                if let state = workspace.link.label(connected: workspace.connected) {
                    Text(state).font(.caption).foregroundStyle(.secondary)
                }
                Menu { filterPicker } label: {
                    Label("Show: " + workspace.filter, systemImage: workspace.filter == "All"
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("chat-filter")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).textCase(nil)
            #endif
        }
    }
}

struct ConversationMode: View {
    @Binding var mode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(mode == "agent" ? "Agent can work with files and run commands." : "Chat only · No workspace access")
                .font(.footnote).foregroundStyle(.secondary)
            Button(mode == "agent" ? "Use Chat instead" : "Use Agent instead") {
                mode = mode == "agent" ? "chat" : "agent"
            }.buttonStyle(.borderless)
        }
    }
}

struct ChatForm: View {
    let workspace: Workspace
    let projectID: String?
    let chat: Record?
    let createProject: Bool
    let done: (Record?) -> Void
    /// A new chat's form offers a temporary one instead (nothing saved, nothing in recents).
    var temporary: (() -> Void)? = nil
    @State private var name = ""
    @State private var mode = "agent"
    @State private var engine = "pi"
    @State private var model = ""
    @State private var thinking = ""
    @State private var memory = true
    @State private var ultra = false
    @State private var project = ""
    @State private var saving = false
    @State private var failure: String?
    @State private var confirmMove = false

    var options: [Record] { chat?.isCode == true ? workspace.codeModels : workspace.models }
    var selectedModel: Record? { options.first { $0.id == (model.isEmpty ? workspace.defaults.text(mode) : model) } }
    var body: some View {
        Form {
            if let failure { Text(failure).foregroundStyle(.red) }
            if createProject || chat != nil { TextField(createProject ? "Project name" : "Chat title",text:$name) }
            if !createProject {
                if chat == nil {
                    Picker("Engine",selection:$engine) {
                        Text("Pi").tag("pi")
                        Text("DSH").tag("dsh")
                    }
                }
                if chat?.isCode != true {
                    Picker("Project", selection:$project) {
                        Text("Personal").tag("")
                        ForEach(workspace.projects) { Text($0.text("name")).tag($0.id) }
                    }
                }
                HealthPicker(workspace: workspace, models: options, selection: $model) {
                    if chat == nil { Text("Account default").tag("") }
                }.onChange(of:model) { _,newModel in
                    thinking = newModel == chat?.text("model") ? chat?.text("thinking") ?? "" : ""
                }
                Picker("Reasoning", selection:$thinking) {
                    Text("Default").tag("")
                    ForEach(selectedModel?.strings("thinkingLevels") ?? [],id:\.self) { Text($0.capitalized).tag($0) }
                }
                if chat?.flag("ultraAvailable") ?? (workspace.account.fields["defaultUltra"] != nil) {
                    Toggle("Ultra helpers",isOn:$ultra)
                    if ultra && chat?.flag("ultraNeedsUpdate") == true {
                        Text("Update this computer’s companion to start helpers.").font(.caption)
                    }
                }
                if chat?.isCode != true { Toggle("Use memory",isOn:$memory) }
                if chat == nil { ConversationMode(mode: $mode) }
            }
            if let temporary {
                Section {
                    Button("Start a temporary chat",systemImage:"timer",action:temporary).accessibilityIdentifier("temporary-chat")
                } footer: { Text("Stays out of your history and recents. It is deleted when you leave it.") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(createProject ? "New project" : chat == nil ? "New conversation" : "Chat settings")
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel") { done(nil) }.disabled(saving) }
            ToolbarItem(placement:.confirmationAction) {
                Button(chat == nil ? "Create" : "Save") {
                    if let chat, project != chat.text("projectId") { confirmMove = true }
                    else { save() }
                }.disabled(saving || (createProject && name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
            }
        }
        .confirmationDialog("Move this conversation? Project members may see its history and files.",isPresented:$confirmMove,titleVisibility:.visible) {
            Button("Move chat") { save() }
        }
        .onAppear {
            project = projectID ?? ""
            ultra = chat?.flag("ultra") ?? workspace.account.flag("defaultUltra")
            if chat == nil {
                engine = workspace.account.text("defaultHarness","pi")
            }
            if let chat {
                name = chat.text("title"); model = chat.text("model"); memory = chat.flag("memoryEnabled")
                thinking = chat.text("thinking")
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                if createProject {
                    let result = try await workspace.api.call("/api/projects","POST",["name":name,"instructions":""])
                    done(result.object("project"))
                } else {
                    var fields: [String:Any] = [:]
                    if let chat {
                        guard let current = workspace.chats.first(where: { $0.id == chat.id }),
                              !current.managed && workspace.canControl(current) else {
                            throw CoreError("This conversation is now read-only.")
                        }
                        if name != chat.text("title") { fields["title"] = name }
                    } else { fields = ["mode":mode, "harness":engine] }
                    if let chat {
                        if chat.flag("ultraAvailable") && ultra != chat.flag("ultra") { fields["ultra"] = ultra }
                    } else if workspace.account.fields["defaultUltra"] != nil { fields["ultra"] = ultra }
                    if project != (chat?.text("projectId") ?? "") {
                        fields["projectId"] = project.isEmpty ? NSNull() : project as Any
                    }
                    if !model.isEmpty && model != chat?.text("model") { fields["model"] = model }
                    if !thinking.isEmpty && thinking != chat?.text("thinking") { fields["thinking"] = thinking }
                    if chat?.isCode != true && chat?.flag("memoryEnabled") != memory { fields["memoryEnabled"] = memory }
                    let path = chat.map { "/api/chats/\($0.id)" } ?? "/api/chats"
                    let response = try await workspace.api.call(path, chat == nil ? "POST" : "PATCH",fields)
                    done(response.object("chat"))
                }
            } catch { failure = error.localizedDescription; workspace.report(error) }
        }
    }
}
