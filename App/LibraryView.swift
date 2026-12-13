// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers
import AdastrionClient

struct ExportedFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

struct LibraryView: View {
    let workspace: Workspace
    let place: LibraryLocation
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [Record] = []
    @State private var search = ""
    @State private var loading = true
    @State private var busy = false
    @State private var problem: String?
    @State private var rename: Record?
    @State private var remove: Record?
    @State private var name = ""
    @State private var editing = false
    @State private var importing = false
    @State private var exporting = false
    @State private var export: ExportedFile?
    @State private var exportName = ""
    @State private var request = UUID()

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if !place.trash && place.parent == nil && search.isEmpty {
                Section {
                    NavigationLink("Trash") {
                        LibraryView(workspace:workspace,place:LibraryLocation(project:place.project,trash:true),title:"Trash")
                    }
                    if place.project == nil && !workspace.projects.isEmpty {
                        Menu("Project files") {
                            ForEach(workspace.projects) { project in
                                NavigationLink(project.text("name")) {
                                    LibraryView(workspace:workspace,place:LibraryLocation(project:project.id),title:project.text("name"))
                                }
                            }
                        }
                    }
                }
            }
            if !place.trash {
                Section {
                    TextField("Search this library",text:$search).autocorrectionDisabled()
                    if search.isEmpty {
                        HStack {
                            Button("New folder",systemImage:"folder.badge.plus") { rename = nil; name = ""; editing = true }
                            Spacer()
                            Button("Upload",systemImage:"square.and.arrow.up") { importing = true }
                        }.buttonStyle(.borderless)
                        if place.project != nil { Text("Uploads are shared with this project.").font(.caption) }
                    }
                }
            }
            if loading || busy { ProgressView() }
            Section(search.isEmpty ? "Contents" : "Search results") {
                if entries.isEmpty && !loading && problem == nil { Text("No files here.").foregroundStyle(.secondary) }
                ForEach(entries) { entry in
                    HStack {
                        if place.trash {
                            Label(entry.text("name"),systemImage:"trash")
                            Spacer()
                            Button("Restore") { change(entry) }.buttonStyle(.borderless)
                        } else {
                            if entry.text("kind") == "folder" {
                                NavigationLink {
                                    LibraryView(workspace:workspace,place:LibraryLocation(project:place.project,parent:entry.id),title:entry.text("name"))
                                } label: { Label(entry.text("name"),systemImage:"folder") }
                            } else {
                                NavigationLink {
                                    LibraryFileView(workspace:workspace,place:place,entry:entry) { await load() }
                                } label: { Label(entry.text("name"),systemImage:"doc") }.accessibilityIdentifier("export-" + entry.id)
                                Spacer()
                            }
                            Menu {
                                if entry.text("kind") == "file" { Button("Export copy") { download(entry) } }
                                Button("Rename") { rename = entry; name = entry.text("name"); editing = true }
                                Button("Move to trash",role:.destructive) { remove = entry }
                            } label: { Label("File actions",systemImage:"ellipsis.circle").labelStyle(.iconOnly) }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .navigationTitle(title)
        .toolbar {
            if place.parent == nil && !place.trash && place.project == nil { Button("Done") { dismiss() } }
        }
        .task(id: search) {
            if !search.isEmpty { try? await Task.sleep(for:.milliseconds(300)) }
            if !Task.isCancelled { await load() }
        }
        .refreshable { await load() }
        .alert(rename == nil ? "New folder" : "Rename",isPresented:$editing) {
            TextField("Name",text:$name)
            Button("Save") { change(rename, newName:name) }
            Button("Cancel",role:.cancel) {}
        }
        .confirmationDialog("Move “\(remove?.text("name") ?? "")” to trash?",isPresented:Binding(get:{remove != nil}, set:{if !$0 {remove = nil}}),titleVisibility:.visible,presenting:remove) { item in
            Button("Move to trash",role:.destructive) { change(item) }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            switch result {
            case .success(let url): upload(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .fileExporter(isPresented:$exporting,document:export,contentType:.data,defaultFilename:exportName) { result in
            export = nil
            if case .failure(let error) = result { problem = error.localizedDescription }
        }
    }

    private func load() async {
        let id = UUID()
        request = id
        loading = true
        let term = search
        defer { if request == id { loading = false } }
        do {
            let response = try await workspace.api.call("/api/library",query:place.listQuery(search:term))
            guard !Task.isCancelled, request == id, term == search else { return }
            entries = response.records("entries")
            problem = nil
        } catch {
            if !Task.isCancelled && request == id { entries = []; problem = error.localizedDescription }
        }
    }

    private func change(_ item: Record?, newName: String? = nil) {
        execute {
            let action: Change
            if let item { action = try place.change(item, name:newName) }
            else { action = try place.newFolder(newName ?? "") }
            _ = try await action.send(using:workspace.api)
            await load()
        }
    }

    private func execute(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch { problem = error.localizedDescription }
        }
    }

    private func upload(_ url: URL) {
        execute {
            let file = try await DraftFile.importOriginal(url)
            _ = try await workspace.api.upload(file,toLibrary:place)
            await load()
        }
    }

    private func download(_ entry: Record) {
        execute {
            let data = try await workspace.api.download(entry, from:place)
            exportName = (entry.text("name","file") as NSString).lastPathComponent
            export = ExportedFile(data)
            exporting = true
        }
    }
}

extension DraftFile {
    static func importOriginal(_ url: URL) async throws -> DraftFile {
        try await Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
                guard attrs.isRegularFile == true, let size = attrs.fileSize, size <= 32*1024*1024 else {
                    throw CoreError("Select one file up to 32 MB.")
                }
                return try DraftFile(name:url.lastPathComponent,data:Data(contentsOf:url),image:false)
            }.value
    }
}
