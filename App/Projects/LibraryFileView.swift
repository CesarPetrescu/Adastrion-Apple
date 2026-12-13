// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import AdastrionClient

/// One library file: its versions, export, the reference agents read, a new version, text editing and where chats used it.
struct LibraryFileView: View {
    let workspace: Workspace
    let place: LibraryLocation
    @State var entry: Record
    let changed: () async -> Void
    @State private var versions: [Record] = []
    @State private var uses: [Record] = []
    @State private var version = ""
    @State private var preview: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var export: ExportedFile?
    @State private var activity = ScreenActivity()
    @State private var copied = false
    private var selected: Record { versions.first { $0.id == version } ?? Record() }
    private var current: Record { selected.id.isEmpty ? entry : LibraryLocation.entry(entry,at:selected) }

    var body: some View {
        List {
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            Section {
                Picker("Version",selection:$version) {
                    ForEach(versions) { v in
                        Text("v\(v.number("version") ?? 0) · " + String(v.text("createdAt").prefix(10)) + (v.text("authorName").isEmpty ? "" : " · " + v.text("authorName")))
                            .tag(v.id)
                    }
                }.accessibilityIdentifier("file-version")
                Button("Export this version",systemImage:"square.and.arrow.down") {
                    activity.run {
                        export = ExportedFile(try await workspace.api.download(current,from:place))
                        exporting = true
                    }
                }
                Button(copied ? "Reference copied" : "Copy reference",systemImage:"doc.on.doc") {
                    copyText(LibraryLocation.reference(current))
                    copied = true
                }
                Button("Upload new version",systemImage:"square.and.arrow.up") { importing = true }
                if version == entry.text("currentVersionId") {
                    NavigationLink {
                        TextFileEditor(workspace:workspace,source:.library(entry,place)) { await reload() }
                    } label: { Label("Edit as text",systemImage:"pencil") }.accessibilityIdentifier("file-edit")
                }
                if !selected.text("indexError").isEmpty { Text(selected.text("indexError")).font(.caption) }
            } footer: { Text("Copy reference gives a chat this exact version to read.") }
            if let preview {
                Section("Preview") {
                    Text(verbatim:preview).font(.system(.caption,design:.monospaced)).textSelection(.enabled).lineLimit(60)
                }
            }
            Section("Used in chats") {
                if uses.isEmpty { Text("Not used in a chat yet.").foregroundStyle(.secondary) }
                ForEach(uses.indices,id:\.self) { i in
                    Text(uses[i].text("title","Chat") + " · v\(uses[i].number("version") ?? 0)")
                }
            }
            Section("Details") {
                Text("File ID " + entry.id).font(.caption.monospaced()).textSelection(.enabled)
                Text("Version " + version).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle(entry.text("name"))
        .disabled(activity.busy)
        .task { await reload() }
        .task(id:version) { await read() }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:(entry.text("name","file") as NSString).lastPathComponent) { _ in export = nil }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            activity.run {
                let file = try await DraftFile.importOriginal(result.get())
                _ = try await workspace.api.replace(entry,with:file,in:place)
                await reload()
            }
        }
    }

    private func reload() async {
        do {
            let paths = try place.history(entry)
            versions = try await workspace.api.call(paths.versions,query:place.scope).records("versions")
                .sorted { ($0.number("version") ?? 0) > ($1.number("version") ?? 0) }
            uses = try await workspace.api.call(paths.uses,query:place.scope).records("uses")
            if let newest = versions.first {
                entry = LibraryLocation.entry(entry,at:newest).merging(["name":newest.text("name",entry.text("name"))])
                version = newest.id
            }
            await changed()
        } catch { activity.problem = error.localizedDescription }
    }

    private func read() async {
        preview = nil
        guard !version.isEmpty else { return }
        do {
            var query = place.scope
            query["versionId"] = version
            let page = try await workspace.api.call("/api/library/\(entry.id)/read",query:query)
            preview = page.fields["text"] as? String ?? page.text("note","No preview for this format. Export the file to open it.")
        } catch { preview = error.localizedDescription }
    }
}
