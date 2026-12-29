// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Security

@main struct AdastrionWatch: App {
    @State private var login = WatchLogin()
    var body: some Scene {
        WindowGroup {
            if let api = login.api {
                WatchHome(api:api,login:login).id(ObjectIdentifier(api))
            } else { SignIn(login:login) }
        }
    }
}

@Observable @MainActor final class WatchLogin {
    var api:WatchAPI?
    var notice = ""
    var server:String { UserDefaults.standard.string(forKey:"server") ?? "https://chat.adastrion.com" }
    private var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"AdastrionWatch",kSecAttrAccount as String:"active"]
    }
    init() {
        var request = query, result: CFTypeRef?
        request[kSecReturnData as String] = true
        if SecItemCopyMatching(request as CFDictionary,&result) == errSecSuccess,
           let data = result as? Data, let pair = try? JSONDecoder().decode([String].self,from:data),
           pair.count == 2, let client = try? WatchAPI(pair[0],cookie:pair[1]) { activate(client) }
    }
    private func activate(_ client:WatchAPI) {
        client.revoked = { [weak self,weak client] in
            Task { @MainActor in
                guard let self, let client, self.api === client else { return }
                self.clear(); self.notice = "Watch signed out."
            }
        }
        api = client
    }
    func save(_ host:String,_ token:String) throws {
        let client = try WatchAPI(host,cookie:token)
        var record = query
        record[kSecValueData as String] = try JSONEncoder().encode([host,token])
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        guard SecItemAdd(record as CFDictionary,nil) == errSecSuccess else {
            throw WatchFailure("Couldn't save this session. Remove it in Smartwatch settings and try again.")
        }
        UserDefaults.standard.set(host,forKey:"server")
        notice = ""; activate(client)
    }
    func clear() { api = nil; SecItemDelete(query as CFDictionary) }
}

private struct SignIn:View {
    let login:WatchLogin
    @State private var address = ""
    @State private var code = ""
    @State private var attempt:UUID?
    var body: some View {
        ScrollView {
            Text("Adastrion").font(.headline)
            if let _ = attempt {
                if code.isEmpty { ProgressView() }
                else {
                    Text(code).font(.title3.monospaced().bold()).minimumScaleFactor(0.7)
                    Text("On your phone, open Tools → Smartwatch and check this code.").font(.footnote)
                    Text(address).font(.caption2)
                }
                Button("Cancel") { attempt = nil; code = "" }
            } else {
                if !login.notice.isEmpty { Text(login.notice).font(.caption) }
                TextField("HTTPS server",text:$address).autocorrectionDisabled()
                Button("Get a code") { login.notice = ""; code = ""; attempt = UUID() }
            }
        }
        .onAppear { address = login.server }
        .task(id:attempt) {
            guard let start = attempt else { return }
            do {
                let api = try WatchAPI(address)
                let grant = try await api.call("/api/watch/authorize",["name":"Apple Watch"])
                guard !Task.isCancelled, start == attempt, !grant.text("deviceCode").isEmpty else { return }
                code = grant.text("userCode")
                let expires = Date().addingTimeInterval(Double(min(600,grant.number("expiresIn"))))
                while Date() < expires {
                    try await Task.sleep(for:.seconds(max(5,min(60,grant.number("interval")))))
                    if let token = try await api.redeem(grant.text("deviceCode")) {
                        guard !Task.isCancelled, start == attempt else { return }
                        try login.save(address,token)
                        return
                    }
                }
                throw WatchFailure("Code expired.")
            } catch {
                if !Task.isCancelled && start == attempt { login.notice = error.localizedDescription; attempt = nil }
            }
        }
    }
}

private struct WatchHome:View {
    let api:WatchAPI
    let login:WatchLogin
    @State private var chats:[Row] = []
    @State private var needs:[Row] = []
    @State private var devices:[Row] = []
    @State private var errorText = ""
    @State private var email = ""
    @State private var stopping:Row?
    @State private var message = ""
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            List {
                NavigationLink { WatchChat(api:api) } label: { Label("New chat",systemImage:"plus") }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.orange) }
                if !message.isEmpty { Text(message).font(.caption) }
                let decisions = needs.filter { $0.text("kind") != "command" }
                let failures = needs.filter { $0.text("kind") == "command" }
                if !decisions.isEmpty {
                    Section("Needs you") {
                        ForEach(decisions.indices,id:\.self) { i in need(decisions[i]) }
                    }
                }
                if !failures.isEmpty {
                    Section("Failures") {
                        ForEach(failures.indices,id:\.self) { i in
                            VStack(alignment:.leading) {
                                Text(failures[i].text("state") == "recovery" ? "Message needs review" : "Message failed")
                                Text("Review in the phone Inbox before retrying.").font(.caption)
                            }
                        }
                    }
                }
                Section("Chats") {
                    ForEach(chats) { c in
                        NavigationLink { WatchChat(api:api,id:c.id) } label: {
                            VStack(alignment:.leading) {
                                Text(c.text("title").isEmpty ? "New chat" : c.text("title")).lineLimit(2)
                                Text(c.text("status")).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !devices.isEmpty {
                    Section("Computers") {
                        ForEach(devices) { device in
                            VStack(alignment:.leading) {
                                Text(device.text("name"))
                                Text(device.yes("online") ? "Online" : "Offline").font(.caption)
                                Button("Stop all",role:.destructive) { stopping = device }
                            }
                        }
                    }
                }
                Button("Refresh") { Task { await refresh() } }
                Text(email).font(.footnote)
                Button("Sign out",role:.destructive) {
                    login.clear()
                    Task { _ = try? await api.call("/api/auth/logout",[:]) }
                }
            }
            .navigationTitle("Adastrion")
            .confirmationDialog("Stop all work on \(stopping?.text("name") ?? "computer")?",isPresented:Binding(get:{stopping != nil},set:{ if !$0 { stopping = nil } }),titleVisibility:.visible,presenting:stopping) { item in
                Button("Stop all",role:.destructive) {
                    Task {
                        do {
                            let r = try await api.call("/api/code/devices/"+item.id+"/stop-all",[:])
                            message = r.number("local") > 0 || r.number("cancelled") > 0 || !(r.data["stopped"] as? [String] ?? []).isEmpty ? "Stopped" : "Stop sent"
                        } catch { message = error.localizedDescription }
                    }
                }
            }
            .task(id:phase) {
                while phase == .active && !Task.isCancelled {
                    await refresh()
                    do { try await Task.sleep(for:.seconds(20)) } catch { return }
                }
            }
        }
    }
    @ViewBuilder private func need(_ n:Row) -> some View {
        if UUID(uuidString:n.text("watchUpdateId")) != nil {
            NavigationLink("Atlas update") { WatchUpdate(api:api,id:n.text("watchUpdateId")) }
        } else if UUID(uuidString:n.text("taskId")) != nil && (n.text("reason") == "consent" || n.text("kind") == "consent") {
            NavigationLink("Review task") { WatchReview(api:api,id:n.text("taskId")) }
        } else if chats.contains(where: { $0.id == n.text("chatId") }) {
            NavigationLink(n.object("request").text("title").isEmpty ? "Open chat" : n.object("request").text("title")) {
                WatchChat(api:api,id:n.text("chatId"))
            }
        } else { Text("Review on your phone").font(.caption) }
    }
    private func refresh() async {
        do {
            email = try await api.call("/api/auth/me").object("user").text("email")
            chats = try await api.call("/api/chats").rows("chats").filter(\.standalone)
            errorText = ""
            needs = (try? await api.call("/api/attention?include=memories,check_ins,watches,routines,actions").rows("items")) ?? []
            devices = []
            if (try? await api.call("/api/code/status").yes("enabled")) == true {
                devices = try await api.call("/api/code/devices").rows("devices").filter { UUID(uuidString:$0.id) != nil }
            }
        } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
}

private struct WatchChat: View {
    let api: WatchAPI
    @State var id = ""
    @State private var draft = ""
    @State private var chatOnly = false
    @State private var answer = ""
    @State private var errorText = ""
    @State private var key = UUID().uuidString
    @State private var busy = false
    @State private var detail = Row()
    @State private var projects:[Row] = []
    @State private var project = ""
    @Environment(\.scenePhase) private var phase
    private var run: Row { detail.object("run") }
    private var path: String { "/api/chats/"+id }
    var body: some View {
        List {
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.orange) }
            if id.isEmpty && !projects.isEmpty {
                Picker("Project",selection:$project) {
                    Text("Personal").tag("")
                    ForEach(projects) { p in Text(p.text("name")).tag(p.id) }
                }
            }
            if run.yes("running") {
                Button("Stop",role:.destructive) { act { _ = try await api.call(path+"/abort",[:]) } }
            }
            ForEach(run.rows("pendingUi")) { q in
                Section(q.text("title")) {
                    Text(q.text("message"))
                    if !q.answerable { Text("Review on your phone") }
                    else if q.text("method") == "confirm" {
                        Button("Yes") { respond(q,true) }
                        Button("No") { respond(q,false) }
                    } else {
                        ForEach(q.data["options"] as? [String] ?? [],id:\.self) { option in
                            Button(option) { respond(q,option) }
                        }
                        TextField("Answer",text:$answer)
                        Button("Submit") { respond(q,answer) }.disabled(answer.isEmpty)
                    }
                }
            }
            TextField("Message",text:$draft).onChange(of:draft) { _,_ in key = UUID().uuidString }
            Button("Send") { send() }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            if id.isEmpty {
                Text(chatOnly ? "Chat only" : "Agent can work with files.").font(.footnote)
                Button(chatOnly ? "Use Agent instead" : "Use Chat instead") { chatOnly.toggle() }
            }
            let messages = detail.rows("messages").filter { !$0.content.isEmpty }
            ForEach(messages.indices.reversed().map { $0 },id:\.self) { i in
                VStack(alignment:.leading,spacing:4) {
                    Text(messages[i].object("message").text("role") == "user" ? "You" : "Adastrion").font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim:messages[i].content).fixedSize(horizontal:false,vertical:true)
                }
            }
        }
        .disabled(busy)
        .navigationTitle(id.isEmpty ? "New chat" : detail.object("chat").text("title"))
        .task(id:[id,phase == .active ? "on":"off"]) {
            if id.isEmpty { projects = (try? await api.call("/api/projects").rows("projects")) ?? []; return }
            while phase == .active && !Task.isCancelled {
                if !busy {
                    do { try await load() } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
                }
                do { try await Task.sleep(for:.seconds(run.yes("running") ? 3 : 15)) } catch { return }
            }
        }
    }
    private func load() async throws {
        let result = try await api.call(path+"?limit=40")
        guard !Task.isCancelled, result.object("chat").id == id else { return }
        detail = result
    }
    private func act(_ job:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; errorText = ""
        Task {
            defer { busy = false }
            do { try await job(); try await load() } catch { errorText = error.localizedDescription }
        }
    }
    private func send() {
        let content = draft, receipt = key
        act {
            if id.isEmpty {
                var body = ["mode":chatOnly ? "chat" : "agent"]
                if !project.isEmpty { body["projectId"] = project }
                let c = try await api.call("/api/chats",body).object("chat")
                guard c.standalone else { throw WatchFailure("Couldn't create a chat.") }
                id = c.id
            }
            _ = try await api.call(path+"/prompt",["text":content,"clientId":receipt])
            draft = ""
        }
    }
    private func respond(_ q:Row,_ value:Any) {
        act {
            try await load()
            guard run.rows("pendingUi").contains(where:{ $0.id == q.id && $0.answerable && $0.text("method") == q.text("method") }) else {
                throw WatchFailure("The question changed.")
            }
            _ = try await api.call(path+"/ui-response",["id":q.id,value is Bool ? "confirmed":"value":value])
            answer = ""
        }
    }
}

private struct WatchUpdate:View {
    let api:WatchAPI
    let id:String
    @Environment(\.dismiss) private var dismiss
    @State private var update = Row()
    @State private var problem = ""
    var body: some View {
        List {
            if !problem.isEmpty { Text(problem) }
            Text(update.object("source").text("title")).font(.headline)
            Text(update.text("condition"))
            let changes = update.rows("changes")
            ForEach(changes.indices,id:\.self) { i in
                Text(changes[i].text("before")+" → "+changes[i].text("after"))
                Text(changes[i].text("why")).font(.caption)
            }
            if update.id == id && !update.yes("read") {
                Button("Mark read") { Task {
                    do { _ = try await api.call("/api/atlas/watch-updates/"+id+"/read",[:]); dismiss() }
                    catch { problem = error.localizedDescription }
                } }
            }
        }.task {
            do { update = try await api.call("/api/atlas/watch-updates/"+id).object("update") }
            catch { problem = error.localizedDescription }
        }
    }
}

private struct WatchReview:View {
    let api:WatchAPI
    let id:String
    @Environment(\.dismiss) private var dismiss
    @State private var digest = ""
    @State private var summary = ""
    @State private var project = ""
    @State private var problem = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var key = UUID().uuidString

    var body: some View {
        ScrollView {
            if !problem.isEmpty { Text(problem) }
            if !digest.isEmpty {
                Text(project).font(.headline)
                Text("Project members can see this material.").foregroundStyle(.orange)
                Text(verbatim:summary).fixedSize(horizontal:false,vertical:true)
                Text("Package " + String(digest.prefix(12))).font(.caption2)
                Button("Allow once") { confirm = true }
                Button("Decline",role:.destructive) { decide("decline") }
            } else if problem.isEmpty { ProgressView() }
        }
        .disabled(busy)
        .confirmationDialog("Send this task to \(project)?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Allow once") { decide("approve") }
        }
        .task {
            do {
                let t = try await api.call("/api/agent-tasks/"+id).object("task")
                let fallback = WatchFailure("Review this task on your phone.")
                guard t.id == id, t.canReview else { throw fallback }
                let page = try await api.call("/api/agent-tasks/"+id+"/events?after=0&limit=200")
                let events = page.rows("events")
                guard events.count < 200, let card = events.last(where:{ $0.text("kind") == "consent" })?.rows("refs").first,
                      !card.text("digest").isEmpty, !card.object("package").text("objective").isEmpty, card.text("destination") != "device_code",
                      card.text("destination") != "existing_chat" else { throw fallback }
                let projectID = card.text("projectId").isEmpty ? t.text("projectId") : card.text("projectId")
                guard let p = try await api.call("/api/projects").rows("projects").first(where:{ $0.id == projectID }) else { throw fallback }
                project = p.text("name")
                guard let review = card.projectReview else { throw fallback }
                summary = review
                digest = card.text("digest")
            } catch { problem = error.localizedDescription }
        }
    }
    private func decide(_ decision:String) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                _ = try await api.call("/api/agent-tasks/"+id+"/consent",["decision":decision,"digest":digest,"requestKey":key])
                dismiss()
            } catch { problem = error.localizedDescription; digest = "" }
        }
    }
}
