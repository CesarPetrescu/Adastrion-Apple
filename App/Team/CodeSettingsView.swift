// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Your computers (/code/devices): online state, rename, stop all, remove, and each folder's switches.
struct DevicesView: View {
    let workspace: Workspace
    @State private var devices: [Record]?
    @State private var problem: String?
    var body: some View {
        List {
            Problem(text:problem)
            if devices == nil && problem == nil { ProgressView() }
            if devices?.isEmpty == true { Text("No computers yet. Run adastrion login on a computer to add it.").foregroundStyle(.secondary) }
            ForEach(devices ?? []) { device in
                NavigationLink { DeviceDetail(workspace:workspace,initial:device) } label: {
                    LabeledContent(device.text("name","Computer"),value:device.flag("online") ? "Online" : "Offline")
                }.accessibilityIdentifier("device-" + device.id)
            }
            NavigationLink("Project permissions") { PermissionsView(workspace:workspace) }
        }
        .navigationTitle("Your computers")
        .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        do { devices = try await workspace.api.call("/api/code/devices").records("devices"); problem = nil }
        catch { problem = error.localizedDescription }
    }
}

private struct DeviceDetail: View {
    let workspace: Workspace
    let initial: Record
    @Environment(\.dismiss) private var dismiss
    @State private var device: Record?
    @State private var name = ""
    @State private var problem: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var confirm: DeviceAction?
    private var current: Record { device ?? initial }

    var body: some View {
        Form {
            Problem(text:problem)
            if let notice { Text(notice) }
            Section {
                LabeledContent("State",value:current.flag("online") ? "Online" : "Offline")
                TextField("Name",text:$name)
                Button("Rename") { act(.rename(name)) }.disabled(name.trimmingCharacters(in:.whitespaces).isEmpty || name == current.text("name"))
            }
            Section("Folders") {
                let folders = workspace.folders.filter { $0.text("deviceId") == current.id }
                if folders.isEmpty { Text("No registered folders.").foregroundStyle(.secondary) }
                ForEach(folders) { folder in
                    NavigationLink { PermissionsView(workspace:workspace,folder:folder.id) } label: {
                        LabeledContent(folder.text("name"),value:[folder.flag("appControl") ? "App control" : "",folder.flag("atlasDelegation") ? "Atlas" : ""]
                            .filter { !$0.isEmpty }.joined(separator:" · "))
                    }
                }
            }
            Section {
                Button("Stop all on \(current.text("name"))",role:.destructive) { confirm = .stopAll }
                Button("Remove \(current.text("name"))",role:.destructive) { confirm = .remove }
                Text("Removing signs the computer out at once. Nothing on it is deleted; run adastrion login there to add it again.").font(.caption)
            }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle(current.text("name","Computer"))
        .onAppear { if name.isEmpty { name = current.text("name") } }
        .confirmationDialog(confirmTitle,isPresented:Binding(get:{confirm != nil},set:{ if !$0 { confirm = nil } }),titleVisibility:.visible,presenting:confirm) { action in
            Button(confirmButton(action),role:.destructive) { act(action) }
            Button("Cancel",role:.cancel) {}
        } message: { action in
            if case .remove = action { Text("The computer is signed out at once and stops taking work from this account.") }
            else { Text("Every session of yours on it stops, and its waiting prompts are cancelled.") }
        }
    }

    private var confirmTitle: String {
        if case .remove = confirm { return "Remove \(current.text("name"))?" }
        return "Stop all on \(current.text("name"))?"
    }
    private func confirmButton(_ action: DeviceAction) -> String { if case .remove = action { return "Remove" } else { return "Stop all" } }

    private func act(_ action: DeviceAction) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await action.change(for:current).send(using:workspace.api)
                switch action {
                case .remove:
                    await workspace.refresh()
                    dismiss()
                case .stopAll: notice = "Stopped \(result.fields["stopped"].flatMap { ($0 as? [Any])?.count } ?? 0) sessions."
                case .rename: if !result.object("device").id.isEmpty { device = result.object("device"); name = result.object("device").text("name") }
                }
                problem = nil
            } catch { problem = error.localizedDescription }
        }
    }
}

/// Project files allowed on computers (/code/permissions): each folder's remote switches and its project choices.
struct PermissionsView: View {
    let workspace: Workspace
    var folder: String? = nil
    @State private var folders: [Record]?
    @State private var devices: [Record] = []
    @State private var problem: String?

    var body: some View {
        List {
            Text("Choose, for each folder on your computers, whether Atlas may send a project’s instructions, answers and files there.").font(.callout)
            Problem(text:problem)
            if folders == nil && problem == nil { ProgressView() }
            if folders?.isEmpty == true {
                ContentUnavailableView("Connect a folder first",systemImage:"folder",description:Text("Add a folder in Adastrion Code on your computer, then choose its project permissions here."))
            }
            ForEach(folders ?? []) { item in
                FolderPermissions(workspace:workspace,folder:item,computer:devices.first { $0.id == item.text("deviceId") }?.text("name") ?? "Computer") {
                    await load()
                }
            }
            Section {
                Text("Allow covers future tasks and file transfers from that project. Ask asks you for each future task. Block stops further project data at the next access check; it cannot erase data already delivered to the computer.")
                Text("App control and Atlas must also be on in the folder, which you turn on in Adastrion Code on the computer.")
            }.font(.caption)
        }
        .navigationTitle("Project permissions")
        .task { await load() }.refreshable { await load() }
    }

    private func load() async {
        do {
            async let d = workspace.api.call("/api/code/devices")
            async let w = workspace.api.call("/api/code/workspaces")
            let (computers, list) = try await (d, w)
            devices = computers.records("devices")
            folders = list.records("workspaces").filter { folder == nil || $0.id == folder }
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

private struct FolderPermissions: View {
    let workspace: Workspace
    let folder: Record
    let computer: String
    let changed: () async -> Void
    @State private var projects: [Record]?
    @State private var problem: String?
    @State private var busy = false
    @State private var turnOff: FolderAction?
    @State private var allow: Record?
    private let labels = ["allow":"Allow automatically","ask":"Ask for each task","deny":"Block"]

    var body: some View {
        Section {
            Problem(text:problem)
            Text(folder.text("displayPath")).font(.caption).foregroundStyle(.secondary)
            switchRow("App control",folder.flag("appControl"),.turnOffAppControl)
            switchRow("Atlas",folder.flag("atlasDelegation"),.turnOffAtlas)
            if projects == nil && problem == nil { ProgressView() }
            if projects?.isEmpty == true { Text("No projects you can choose for.").foregroundStyle(.secondary) }
            ForEach(Array((projects ?? []).enumerated()),id:\.offset) { _, project in
                Picker(project.text("name"),selection:Binding(get:{ project.text("policy","ask") },set:{ choose(project,$0) })) {
                    ForEach(["allow","ask","deny"],id:\.self) { Text(labels[$0] ?? $0).tag($0) }
                }
            }
        } header: { Text("\(computer) / \(folder.text("name"))") }
        .disabled(busy)
        .task(id:folder.id) { await load() }
        .confirmationDialog(turnOffTitle,isPresented:Binding(get:{turnOff != nil},set:{ if !$0 { turnOff = nil } }),titleVisibility:.visible,presenting:turnOff) { action in
            Button("Turn off",role:.destructive) { send(action) }
            Button("Cancel",role:.cancel) {}
        } message: { action in
            if case .turnOffAppControl = action {
                Text("Chats in this folder can no longer be started or steered from the web or the apps. Turning it on again is asked on the computer.")
            } else { Text("Atlas stops working in this folder at once. Turning it on again is asked on the computer.") }
        }
        .confirmationDialog("Allow \(allow?.text("name") ?? "") in \(folder.text("name"))?",isPresented:Binding(get:{allow != nil},set:{ if !$0 { allow = nil } }),
                            titleVisibility:.visible,presenting:allow) { project in
            Button("Allow") { send(.project(project,policy:"allow")) }
            Button("Cancel",role:.cancel) {}
        } message: { _ in
            Text("Atlas may send this project’s instructions, answers and files to this folder for future tasks without asking each time. You can change it back to Ask or Block here.")
        }
    }

    private var turnOffTitle: String {
        if case .turnOffAppControl = turnOff { return "Turn off app control for \(folder.text("name"))?" }
        return "Turn off Atlas for \(folder.text("name"))?"
    }

    private func switchRow(_ title: String, _ on: Bool, _ action: FolderAction) -> some View {
        LabeledContent(title) {
            if on { Button("Turn off",role:.destructive) { turnOff = action }.accessibilityIdentifier("turn-off-" + title) }
            else { Text("Off · turned on at the computer").font(.caption) }
        }
    }

    private func choose(_ project: Record, _ policy: String) {
        guard policy != project.text("policy","ask") else { return }
        if policy == "allow" { allow = project } else { send(.project(project,policy:policy)) }
    }

    private func send(_ action: FolderAction) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await action.change(for:folder).send(using:workspace.api)
                if case .project = action { projects = result.records("projects") } else {
                    await workspace.refresh()
                    await changed()
                }
                problem = nil
            } catch {
                problem = error.localizedDescription
                await load()
            }
        }
    }

    private func load() async {
        do { projects = try await workspace.api.call("/api/code/workspaces/\(folder.id)/projects").records("projects") }
        catch { problem = error.localizedDescription }
    }
}
