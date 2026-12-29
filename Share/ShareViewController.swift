// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import AdastrionClient

/// Adastrion Code in the share sheet. It copies what was shared into the App Group with a destination,
/// and the app turns it into a composer draft. No network here, and nothing is ever sent.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        // Signed without a usable App Group: no box, and the sheet says so instead of taking anything.
        let box = ShareBox.group(bundleID:Bundle.main.bundleIdentifier ?? "",info:Bundle.main.infoDictionary ?? [:],
                                 container:{ FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:$0) })
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let host = UIHostingController(rootView:SharePicker(box:box,providers:providers) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems:nil,completionHandler:nil)
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent:self)
    }
}

/// Copies one shared file, refusing what the app would refuse anyway.
private func copyShared(_ source: URL, to target: URL) throws {
    let info = try source.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
    guard info.isRegularFile == true, let size = info.fileSize, size <= 20 * 1024 * 1024 else {
        throw CoreError("Share files up to 20 MB.")
    }
    try FileManager.default.copyItem(at:source,to:target)
}

private struct SharePicker: View {
    let box: ShareBox?
    let providers: [NSItemProvider]
    let close: () -> Void
    @State private var drop = SharedDrop()
    @State private var targets: [ShareTarget] = []
    @State private var choice = ""
    /// The signed-in account the app last named. Without one, nothing is taken.
    @State private var owner: SignIn?
    @State private var loading = true
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if box == nil {
                    Text("This copy of Adastrion Code was signed without an App Group, so it can’t take shares. Use Open in Adastrion Code for files, or copy and paste.")
                } else if !loading && owner == nil {
                    Text("Open Adastrion Code and sign in, then share again.")
                } else {
                    Section("Sharing") {
                        if loading { ProgressView() }
                        if !drop.text.isEmpty { Text(drop.text).lineLimit(4) }
                        ForEach(drop.files,id:\.self) { Label(URL(fileURLWithPath:$0).lastPathComponent,systemImage:"doc") }
                        if let problem { Text(problem).foregroundStyle(.red) }
                    }
                    Section {
                        Picker("Add as a draft to",selection:$choice) {
                            Text("New conversation").tag("")
                            ForEach(targets) { target in
                                Text(target.project ? "New conversation in \(target.title)" : target.title)
                                    .tag((target.project ? "project:" : "chat:") + target.id)
                            }
                        }.pickerStyle(.inline)
                        if !choice.hasPrefix("chat:") && !loading {
                            if allowsChat {
                                Button(drop.chatOnly == true ? "Use Agent instead" : "Use Chat instead") {
                                    drop.chatOnly = drop.chatOnly != true
                                }
                            } else {
                                Text("Agent handles shared documents.").font(.footnote)
                            }
                        }
                    } footer: {
                        Text("Nothing is sent. Open Adastrion Code to review the draft.")
                    }
                }
            }
            .navigationTitle("Adastrion Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("Cancel") { box?.remove(drop); close() }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Add") { save() }.disabled(loading || box == nil || owner == nil || (drop.text.isEmpty && drop.files.isEmpty))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        guard let box, let saved = box.targets else { return }
        owner = saved.owner
        drop.owner = saved.owner
        targets = saved.targets
        var lines: [String] = []
        for provider in providers {
            let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            do {
                if let type = types.first(where: { $0.conforms(to:.url) }) {
                    guard let url = try await provider.loadItem(forTypeIdentifier:type.identifier) as? URL else { continue }
                    if url.isFileURL { try add(url) } else { lines.append(url.absoluteString) }
                } else if provider.suggestedName == nil, let type = types.first(where: { $0.conforms(to:.plainText) }) {
                    let item = try await provider.loadItem(forTypeIdentifier:type.identifier)
                    if let text = item as? String { lines.append(text) }
                    else if let data = item as? Data { lines.append(String(decoding:data,as:UTF8.self)) }
                    else if let url = item as? URL, url.isFileURL { try add(url) }
                } else if let type = types.first(where: { $0.conforms(to:.data) }) {
                    try await copy(provider,type,into:box)
                }
            } catch { problem = error.localizedDescription }
        }
        drop.text = lines.joined(separator:"\n")
    }

    private func add(_ url: URL) throws {
        guard let box else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let slot = try box.slot(for:drop,named:url.lastPathComponent)
        try copyShared(url,to:slot.url)
        drop.files.append(slot.path)
    }

    private func copy(_ provider: NSItemProvider, _ type: UTType, into box: ShareBox) async throws {
        var name = provider.suggestedName ?? "Shared file"
        if URL(fileURLWithPath:name).pathExtension.isEmpty, let ext = type.preferredFilenameExtension { name += "." + ext }
        let slot = try box.slot(for:drop,named:name)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void,Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier:type.identifier) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    try copyShared(url,to:slot.url)
                    done.resume()
                } catch { done.resume(throwing:error) }
            }
        }
        drop.files.append(slot.path)
    }

    private var allowsChat: Bool {
        drop.files.allSatisfy { UTType(filenameExtension: ($0 as NSString).pathExtension)?.conforms(to:.image) == true }
    }

    private func save() {
        guard let box else { return }
        // Signed out or into another account since this sheet opened: its chats are no longer the app's.
        guard let owner, box.targets?.owner == owner else {
            box.remove(drop)
            self.owner = nil
            return
        }
        drop.chat = choice.hasPrefix("chat:") ? String(choice.dropFirst(5)) : nil
        drop.project = choice.hasPrefix("project:") ? String(choice.dropFirst(8)) : nil
        do {
            try box.finish(drop)
            close()
        } catch { problem = error.localizedDescription }
    }
}
