// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// Edits a UTF-8 text file in place. Saving checks nobody saved since it opened; leaving asks before dropping edits.
struct TextFileEditor: View {
    let workspace: Workspace
    let source: TextDocument.Source
    var saved: () async -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var document: TextDocument?
    @State private var text = ""
    @State private var activity = ScreenActivity()
    @State private var conflict = false
    @State private var leaving = false
    private var dirty: Bool { document.map { $0.text != text } ?? false }

    var body: some View {
        VStack(spacing:0) {
            if let problem = activity.problem, !conflict { Text(problem).foregroundStyle(.red).padding(6) }
            if document?.unprotected == true {
                Label("This server can't protect a save from a change made just before it. Update the server to close that gap.",systemImage:"exclamationmark.shield")
                    .font(.caption).foregroundStyle(.orange).padding(6).accessibilityIdentifier("text-unprotected")
            }
            if document == nil {
                if activity.problem == nil { ProgressView().frame(maxHeight:.infinity) }
                else { Button("Retry") { Task { await open() } }.frame(maxHeight:.infinity) }
            } else {
                TextEditor(text:$text)
                    .font(.system(.body,design:.monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .accessibilityIdentifier("text-editor")
            }
        }
        .navigationTitle((dirty ? "• " : "") + (document?.name ?? "Text file"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty)
        #endif
        .interactiveDismissDisabled(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement:.cancellationAction) { Button("Discard…") { leaving = true } }
            }
            ToolbarItem(placement:.confirmationAction) {
                Button("Save") { save() }.keyboardShortcut("s",modifiers:.command)
                    .disabled(!dirty || activity.busy).accessibilityIdentifier("text-save")
            }
        }
        .task { if document == nil { await open() } }
        .confirmationDialog("Discard your changes to \(document?.name ?? "this file")?",isPresented:$leaving,titleVisibility:.visible) {
            Button("Discard changes",role:.destructive) { text = document?.text ?? text; dismiss() }
            Button("Keep editing",role:.cancel) {}
        }
        .alert("Someone else saved this file",isPresented:$conflict) {
            Button("Copy my text") { copyText(text) }
            Button("Reload the newest version, dropping my changes",role:.destructive) { Task { await open() } }
            Button("Keep editing",role:.cancel) {}
        } message: { Text("Your text was not saved, so their change is kept. Copy your text, reload and apply it again.") }
    }

    /// Swaps in the newest version only once it downloaded; on failure the editor keeps your text.
    private func open() async {
        activity.problem = nil
        do {
            let fresh = try await workspace.api.openText(source)
            document = fresh
            text = fresh.text
        } catch { activity.problem = error.localizedDescription }
    }

    private func save() {
        guard let document else { return }
        let draft = text
        activity.run {
            do {
                self.document = try await workspace.api.save(document,text:draft)
                await saved()
            } catch let error as CoreError where error.code == "conflict" {
                conflict = true
                throw error
            }
        }
    }
}
