// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A task's or work item's run, read only: its messages and tool calls, oldest first, with older pages on request.
struct RunTranscript: View {
    let workspace: Workspace
    let chat: String
    var note = ""
    var files: [String] = []
    var web: ServerPage?
    @State private var transcript = Transcript()
    @State private var loaded = false
    @State private var problem: String?

    var body: some View {
        let list = List {
            Problem(text:problem)
            if !note.isEmpty { Label(note,systemImage:"eye").font(.caption).foregroundStyle(.secondary) }
            if !files.isEmpty {
                DisclosureGroup("Files it changed (\(files.count))") {
                    ForEach(files,id:\.self) { Text(verbatim:$0).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle) }
                    Text("Edits made with its edit tools; a command's changes are not listed.").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !loaded && problem == nil { ProgressView() }
            if transcript.before != nil { Button("Show older messages") { Task { await load(older:true) } } }
            if loaded && transcript.posts.isEmpty { Text("Nothing in this run yet.").foregroundStyle(.secondary) }
            ForEach(transcript.posts) { PostView(api:workspace.api,post:$0) }
            if transcript.running { Label(transcript.activity,systemImage:"ellipsis").foregroundStyle(.secondary) }
        }
        .navigationTitle("Run")
        .task { await load() }.refreshable { await load() }
        if let web { list.webFallback(workspace,web) } else { list }
    }

    private func load(older: Bool = false) async {
        do {
            let page = try await workspace.api.history(chat,before:older ? transcript.before : nil)
            transcript.page(page,older:older)
            loaded = true
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
