// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct ComputersView: View {
    let workspace: Workspace
    let done: (Record?) -> Void
    let viewSessions: (String) -> Void
    var body: some View {
        List {
            NavigationLink { BootAccessView(workspace:workspace) } label: { Label("Portable USB",systemImage:"externaldrive") }
            if workspace.devices.isEmpty {
                ContentUnavailableView("No connected computers",systemImage:"desktopcomputer",
                    description:Text("Sign in to Adastrion Code on your Windows, Linux or Mac computer, then allow a folder."))
            }
            ForEach(workspace.devices) { computer in
                NavigationLink {
                    ComputerView(workspace:workspace,id:computer.id,done:done,viewSessions:viewSessions)
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Label(computer.text("name","Computer"),systemImage:"desktopcomputer").font(.headline)
                        Text([computer.object("environment").text("kind").capitalized,
                              computer.flag("online") ? "Online" : "Offline",
                              computer.text("version")].filter{!$0.isEmpty}.joined(separator:" · ")).font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Computers")
        .refreshable { await workspace.refresh() }
        .toolbar {
            Button("Refresh",systemImage:"arrow.clockwise") { Task { await workspace.refresh() } }
            Button("Done") { done(nil) }
        }
    }
}

private struct ComputerView: View {
    let workspace: Workspace
    let id: String
    let done: (Record?) -> Void
    let viewSessions: (String) -> Void
    var computer: Record? { workspace.devices.first { $0.id == id } }
    var body: some View {
        List {
            Section {
                Button("View Code sessions") { viewSessions(id) }
                if computer?.flag("online") != true { Text("Offline. Reconnect this computer to work here.") }
                else if !workspace.controller.supports(computer) {
                    Text("This connection supports viewing only. Update Core and Adastrion Code to enable Apple controls.")
                } else if !workspace.admissionOpen { Text("New Code sessions are paused.") }
            }
            Section("Registered folders") {
                ForEach(workspace.folders.filter { $0.text("deviceId") == id }) { folder in
                    VStack(alignment:.leading,spacing:6) {
                        Label(folder.text("name"),systemImage:"folder").font(.headline)
                        Text(folder.text("displayPath")).font(.caption.monospaced())
                        NavigationLink("Folder permissions") { PermissionsView(workspace:workspace,folder:folder.id) }
                        Text("App control \(folder.flag("appControl") ? "on" : "off") · Atlas \(folder.flag("atlasDelegation") ? "on" : "off")")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if folder.flag("appControl") && workspace.admissionOpen && computer?.flag("online") == true && workspace.controller.supports(computer) {
                            NavigationLink("New Pi session") { StartCodeView(workspace:workspace,folder:folder,done:done) }
                        }
                    }.padding(.vertical,6)
                }
                Text("Register folders and grant App control on the computer itself. Only start work on a computer you trust.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(computer?.text("name") ?? "Computer")
        .onAppear { workspace.watchedDevice = id }
        .onDisappear { workspace.watchedDevice = nil }
    }
}

private struct StartCodeView: View {
    let workspace: Workspace
    let folder: Record
    let done: (Record?) -> Void
    @State private var model = ""
    @State private var objective = ""
    @State private var worktree = false
    @State private var ultra: Bool?
    @State private var key = UUID()
    @State private var sending = false
    @State private var failure: String?
    @FocusState private var typing: Bool
    var body: some View {
        Form {
            Section("Run on this computer") {
                Text(folder.text("displayPath")).font(.callout.monospaced())
                Text("Pi runs commands as the computer’s user. Choosing a folder does not restrict its access to that folder.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !folder.text("gitRoot").isEmpty { Toggle("Use a new Git worktree",isOn:$worktree) }
                Picker("Model",selection:$model) {
                    Text("Default").tag("")
                    ForEach(workspace.codeModels) { Text($0.text("label",$0.id)).tag($0.id) }
                }
                if workspace.account.fields["defaultUltra"] != nil {
                    Toggle("Ultra helpers",isOn:Binding(get:{ultra ?? workspace.account.flag("defaultUltra")},set:{
                        ultra = $0; key = UUID()
                    }))
                }
                TextField("First task (optional)",text:$objective,axis:.vertical).lineLimit(2...8).focused($typing)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            Button("Start Pi session") { Task { await start() } }.buttonStyle(.borderedProminent)
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        // This short form barely scrolls, so dragging can't dismiss the keyboard; "Done" can.
        .toolbar { ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("Done") { typing = false } } }
        .onChange(of:objective) { _,_ in key = UUID() }
        .onChange(of:worktree) { _,_ in key = UUID() }
        .onChange(of:model) { _,_ in key = UUID() }
        .navigationTitle("New Pi session")
        .interactiveDismissDisabled(sending)
        .disabled(sending)
    }
    private func start() async {
        guard !sending else { return }
        let deviceID = folder.text("deviceId")
        var request: [String:Any] = ["requestId":key.uuidString, "deviceId":deviceID,
            "workspaceId":folder.id, "mode":worktree ? "worktree":"direct", "client":workspace.controller.fields]
        if !model.isEmpty { request["model"] = model }
        if let ultra { request["ultra"] = ultra }
        if !objective.isEmpty { request["objective"] = objective }
        sending = true
        defer { sending = false }
        do {
            let result = try await workspace.api.call("/api/code/sessions","POST",request)
            let chat = result.object("chat")
            guard chat.isCode, !chat.id.isEmpty, chat.execution.text("deviceId") == deviceID,
                  chat.execution.text("workspaceId") == folder.id else { throw CoreError("The computer did not confirm this folder.") }
            let failure = result.object("promptError").text("message")
            if !failure.isEmpty {
                workspace.edit(chat) { $0.text = objective }
                workspace.error = failure
            }
            done(chat)
        } catch { failure = error.localizedDescription; if (error as? CoreError)?.status == 401 { workspace.report(error) } }
    }
}

struct FileInspector: View {
    let workspace: Workspace
    let chat: Record
    @Environment(\.dismiss) private var dismiss
    @State private var files = false
    var body: some View {
        VStack {
            Picker("View",selection:$files) {
                Text("Changes").tag(false)
                Text("Files").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            if files { CodeContents(workspace:workspace,id:chat.id,kind:"files",path:"") } else { CodeChangesView(workspace:workspace,chat:chat) }
        }.navigationTitle("Review")
        .toolbar { Button("Done") { dismiss() } }
    }
}

private struct CodeContents: View {
    let workspace: Workspace
    let id: String
    let kind: String
    let path: String
    @State private var response: Record?
    @State private var failure: String?
    @State private var page = 0

    var body: some View {
        Group {
            if let failure {
                VStack { Text(failure); Button("Retry") { Task { await fetch() } } }.padding()
            } else if let result = response {
                if kind == "changes" { changes(result.object("changes")) }
                else if kind == "diff" { diff(result) }
                else if result.text("kind") == "dir" { directory(result) }
                else if result.flag("binary") || result.flag("linked") {
                    Text("A text preview is unavailable for this file.")
                } else {
                    ScrollView([.vertical,.horizontal]) {
                        VStack(alignment:.leading) {
                            if result.flag("truncated") { Text("Partial file").foregroundStyle(.secondary) }
                            Text(verbatim:result.text("content")).textSelection(.enabled).font(.system(.caption,design:.monospaced))
                        }.padding()
                    }
                }
            } else { ProgressView() }
        }.task(id:page) { await fetch() }
    }

    private func directory(_ result:Record) -> some View {
        let entries = result.records("entries")
        return List {
            if entries.isEmpty { Text("Empty folder") }
            ForEach(entries.indices,id:\.self) { index in
                let entry = entries[index]
                let name = entry.text("name")
                let child = path.isEmpty ? name : path + "/" + name
                if ["file","dir"].contains(entry.text("type")) {
                    NavigationLink {
                        CodeContents(workspace:workspace,id:id,kind:"files",path:child).navigationTitle(name)
                    } label: { Label(name,systemImage:entry.text("type") == "dir" ? "folder":"doc") }
                } else { Label(name,systemImage:"link").foregroundStyle(.secondary) }
            }
            if let more = result.number("more"), more > 0 { Text("\(more) more entries omitted") }
        }
    }

    private func changes(_ result:Record) -> some View {
        let entries = result.records("files")
        return List {
            if result.fields.isEmpty { Text("No change information yet.") }
            else if !result.flag("complete") { Text("Partial coverage. Some changes may be missing.") }
            else if entries.isEmpty { Text("No changes reported.") }
            ForEach(entries.indices,id:\.self) { index in
                let entry = entries[index]
                NavigationLink {
                    CodeContents(workspace:workspace,id:id,kind:"diff",path:entry.text("path")).navigationTitle(entry.text("path"))
                } label: {
                    VStack(alignment:.leading) {
                        Text(entry.text("path")).font(.callout.monospaced())
                        Text(entry.text("change")).foregroundStyle(.secondary)
                    }
                }
            }
            if let more = result.number("more"), more > 0 { Text("\(more) more files omitted") }
        }
    }

    private func diff(_ result: Record) -> some View {
        let lines = result.records("hunks").flatMap { item in ["@@ −\(item.number("oldStart") ?? 0) +\(item.number("newStart") ?? 0) @@"] + item.strings("lines") }
        return VStack {
            if lines.isEmpty { Text("No text diff available for this file.") }
            ScrollView([.horizontal,.vertical]) {
                LazyVStack(alignment:.leading,spacing:2) {
                    ForEach(lines.indices,id:\.self) { i in
                        Text(verbatim:lines[i]).textSelection(.enabled)
                            .foregroundStyle(lines[i].hasPrefix("+") ? Color.green : lines[i].hasPrefix("-") ? Color.red : Color.primary)
                    }
                }.font(.system(.caption,design:.monospaced)).padding()
            }
            if let count = result.number("pages"), count > 1 {
                HStack {
                    Button("Previous") { page -= 1 }.disabled(page == 0)
                    Text("\(page + 1) / \(count)")
                    Button("Next") { page += 1 }.disabled(page + 1 >= count)
                }
            }
        }
    }

    private func fetch() async {
        response = nil; failure = nil
        var query: [String:String] = [:]
        if !path.isEmpty { query["path"] = path }
        if kind == "diff" { query["page"] = String(page) }
        do {
            let result = try await workspace.api.call("/api/code/sessions/\(id)/\(kind)", query:query)
            if !Task.isCancelled { response = result }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
            if (error as? CoreError)?.status == 401 { workspace.report(error) }
        }
    }
}
