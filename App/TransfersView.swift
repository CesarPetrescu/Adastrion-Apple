// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers
import AdastrionClient

struct TransfersView: View {
    let workspace: Workspace
    let chat: Record
    @Environment(\.dismiss) private var dismiss
    @State private var directory = ""
    @State private var entries: [Record] = []
    @State private var more = 0
    @State private var targets: [Record] = []
    @State private var transfers: [Record] = []
    @State private var file = ""
    @State private var target = ""
    @State private var destination = ""
    @State private var key = UUID()
    @State private var problem: String?
    @State private var pollProblem: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var export: ExportedFile?
    @State private var exportName = ""
    @State private var busy = false
    @State private var preview: String?
    private var root: String { "/api/chats/" + chat.id }
    private var uploadAllowed: Bool { !chat.isCode && !chat.managed && chat.text("mode") == "agent" }

    var body: some View {
        List {
            if let problem = problem ?? pollProblem { Text(problem).foregroundStyle(.red) }
            if busy { ProgressView() }
            if !file.isEmpty { selection }
            Section("Workspace /" + directory) {
                if !directory.isEmpty {
                    Button("Up one folder", systemImage:"arrow.up") {
                        browse(directory.split(separator:"/").dropLast().joined(separator:"/"))
                    }
                }
                if uploadAllowed {
                    Button("Upload here",systemImage:"square.and.arrow.up") { importing = true }
                    Text("Files in a shared workspace may be visible to project members.").font(.caption)
                }
                if entries.isEmpty && !busy { Text("No visible files").foregroundStyle(.secondary) }
                ForEach(entries, id:\.nameForTransfer) { entry in
                    let name = entry.nameForTransfer
                    let path = directory.isEmpty ? name : directory + "/" + name
                    let folder = entry.text("type") == "dir"
                    Button {
                        if folder { browse(path) }
                        else {
                            file = path
                            destination = "inputs/" + name
                            target = ""
                            key = UUID()
                            preview = nil
                        }
                    } label: {
                        Label(name,systemImage:folder ? "folder" : file == path ? "checkmark.circle.fill" : "doc")
                    }.disabled(!folder && entry.text("type") != "file")
                }
                if more > 0 { Text("\(more) more entries outside this listing.").font(.caption) }
            }
            Section("Transfers") {
                if transfers.isEmpty { Text("No recent transfers").foregroundStyle(.secondary) }
                ForEach(transfers) { item in transferRow(item) }
            }
        }
        .disabled(busy)
        .navigationTitle("Files and transfers")
        .toolbar {
            Button("Refresh",systemImage:"arrow.clockwise") { browse(directory) }.disabled(busy)
            Button("Done") { dismiss() }
        }
        .task { browse("") }
        .task(id:pending ? workspace.link.generation : nil) {
            guard pending else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for:.seconds(3))
                    if !busy { try await history(polling:true) }
                } catch {
                    if !Task.isCancelled { pollProblem = error.localizedDescription }
                    return
                }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            perform {
                let imported = try await DraftFile.importOriginal(result.get())
                try await workspace.api.workspaceUpload(imported,chat:chat.id,path:directory)
                try await listing(directory)
            }
        }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:exportName) { result in
            export = nil
            if case .failure(let error) = result { problem = error.localizedDescription }
        }
    }

    private var selection: some View {
        Section("Selected file") {
            Text(file).font(.body.monospaced())
            if !chat.isCode {
                Button("Preview text") {
                    perform {
                        let path = file
                        let result = try await workspace.api.call(root + "/files/content",query:["path":path])
                        guard file == path else { return }
                        preview = result.flag("binary") ? "Binary file" : result.text("content","Empty file") +
                            (result.flag("truncated") ? "\n… Preview truncated" : "")
                    }
                }
                if let preview { Text(preview).font(.caption.monospaced()).textSelection(.enabled) }
                if uploadAllowed {
                    NavigationLink("Edit as text") { TextFileEditor(workspace:workspace,source:.workspace(chat:chat.id,path:file)) }
                        .accessibilityIdentifier("workspace-edit")
                }
            }
            Picker("Destination",selection:$target) {
                Text("Export to this device").tag("")
                ForEach(targets, id:\.targetID) { row in
                    Text(row.title + " · " + row.text("location")).tag(row.targetID)
                }
            }.onChange(of:target) { key = UUID() }
            if !target.isEmpty {
                TextField("Destination path",text:$destination)
                    .autocorrectionDisabled().onChange(of:destination) { key = UUID() }
            }
            Button(target.isEmpty ? "Prepare export" : "Request transfer") {
                change(.start(path:file,to:target,name:destination,key:key.uuidString))
            }
            Button("Deselect") { file = ""; preview = nil }
        }
    }

    private func transferRow(_ item: Record) -> some View {
        let state = item.text("state")
        let destinationID = item.text("destinationChatId")
        return VStack(alignment:.leading,spacing:6) {
            Text(item.text("sourcePath")).bold()
            Text("From " + name(item.text("sourceChatId")))
            Text(destinationID.isEmpty ? "Export to this device" : "To " + name(destinationID) + " / " + item.text("destinationPath"))
            Text(state.replacingOccurrences(of:"_",with:" ").capitalized)
                .font(.subheadline).foregroundStyle(.secondary)
            if let size = item.number("size") { Text("\(size) bytes").font(.caption) }
            if !item.text("note").isEmpty { Text(item.text("note")).font(.caption) }
            if state == "awaiting_approval" {
                Text("SHA-256 " + item.text("sha256")).textSelection(.enabled).font(.caption.monospaced())
                Button("Approve this file") { change(.approve(item)) }
            }
            if !terminal(item) { Button("Cancel transfer",role:.destructive) { change(.cancel(item)) } }
            if state == "completed" && destinationID.isEmpty {
                Button("Save a copy") {
                    perform {
                        let data = try await workspace.api.exportTransfer(item,chat:chat.id)
                        let hash = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
                        guard hash == item.text("sha256") else { throw CoreError("The file checksum did not match.") }
                        exportName = (item.text("sourcePath") as NSString).lastPathComponent
                        export = ExportedFile(data)
                        exporting = true
                    }
                }
            }
        }.buttonStyle(.borderless)
    }

    private func name(_ id: String) -> String {
        if id == chat.id { return chat.title }
        if let row = targets.first(where:{ $0.targetID == id }) { return row.title + " · " + row.text("location") }
        return workspace.chats.first(where:{ $0.id == id })?.title ?? id
    }

    private func terminal(_ item: Record) -> Bool {
        ["completed","failed","cancelled","expired"].contains(item.text("state"))
    }
    private var pending: Bool {
        transfers.contains { !terminal($0) && $0.text("state") != "awaiting_approval" }
    }
    private func history(polling: Bool = false) async throws {
        let current = request
        let result = try await workspace.api.call(root + "/file-transfers").records("transfers")
        try Task.checkCancellation()
        if !polling || (!busy && current == request) {
            transfers = result
            pollProblem = nil
        }
    }
    @State private var request = UUID()
    private func listing(_ path: String) async throws {
        let result = try await workspace.api.call(root + "/handoff-files",query:["path":path])
        entries = result.records("entries")
        more = result.number("more") ?? 0
        if directory != path { file = ""; preview = nil }
        directory = path
    }
    private func browse(_ path: String) {
        perform {
            try await history()
            targets = try await workspace.api.call("/api/file-transfer-targets").records("targets")
                .filter { !$0.targetID.isEmpty && $0.targetID != chat.id }
            try await listing(path)
        }
    }
    private func change(_ action: TransferAction) {
        perform {
            _ = try await action.change(for:chat.id).send(using:workspace.api)
            if case .start = action { file = ""; preview = nil; key = UUID() }
            try await history()
        }
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        request = UUID()
        problem = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { problem = error.localizedDescription; workspace.report(error) }
        }
    }
}

private extension Record {
    var nameForTransfer: String { text("name") }
    var targetID: String { text("chatId") }
}
