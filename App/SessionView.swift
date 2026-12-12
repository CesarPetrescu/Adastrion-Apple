// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

struct SessionView: View {
    let session: Session
    @Binding var draft: String
    let send: () -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        Label(session.branch, systemImage: "arrow.triangle.branch")
                            .font(.system(.caption, design: .monospaced))
                        Spacer()
                        Label("Offline demo", systemImage: "network.slash")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)

                    if session.messages.isEmpty {
                        ContentUnavailableView("New session", systemImage: "terminal",
                            description: Text("Try the composer. This demo keeps messages in this window and runs no commands."))
                    }
                    ForEach(session.messages) { message in
                        VStack(alignment: .leading, spacing: 8) {
                            let user = message.author == .user
                            Label(user ? "You" : "Adastrion Code", systemImage: user ? "person" : "terminal.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(user ? Color.secondary : Color.indigo)
                            Text(message.text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if message.id == session.messages.dropFirst().first?.id, let change = session.change {
                                PatchView(change: change)
                                    .padding(.top, 6)
                            }
                        }
                        .id(message.id)
                    }
                    if session.change != nil && session.messages.count == 2 {
                        Button {
                            draft = "Suggest a test for this change."
                            send()
                        } label: {
                            Label("Suggest a test", systemImage: "testtube.2").padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!draft.isEmpty)
                        .accessibilityIdentifier("suggest-test")
                    }
                }
                .frame(maxWidth: 740, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: session.messages.last?.id) { _, last in
                if let last { reader.scrollTo(last, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("Message this demo", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityIdentifier("composer")
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("send-message")
                }
                .frame(maxWidth: 740)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
        .navigationTitle(session.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct PatchView: View {
    let change: CodeChange
    @State private var expanded = true

    var body: some View {
        VStack(spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Label(change.file, systemImage: "doc.plaintext")
                    Spacer()
                    Text("+1 −1").foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .font(.system(.subheadline, design: .monospaced).weight(.medium))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("toggle-patch")
            if expanded {
                Divider()
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        line("−", change.before, .red)
                        line("+", change.after, .green)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    VStack(spacing: 0) {
                        Color.red.opacity(0.09)
                        Color.green.opacity(0.09)
                    }
                }
            }
        }
        .background(.quaternary.opacity(0.4))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }

    private func line(_ sign: String, _ code: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Text(sign).foregroundStyle(color).bold()
            Text(code).textSelection(.enabled)
        }
        .font(.system(.subheadline, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel((sign == "+" ? "Added " : "Removed ") + code)
    }
}
