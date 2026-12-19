// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A temporary chat or agent, as the web and Android have it. Nothing of it reaches the workspace: no chat, draft,
/// recents row, handoff or alert. Leaving this screen or the app ends it, and Core deletes the session.
struct TemporaryView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var session = TemporarySession()
    @State private var socket: URLSessionWebSocketTask?
    @State private var privacy = false
    @State private var now = Date()
    @State private var follow = true

    private var agent: Bool { session.mode == "agent" }

    var body: some View {
        VStack(spacing:0) {
            TranscriptScroll(follow: $follow, live: session.running) {
                VStack(alignment:.leading,spacing:16) { content }.padding()
            }.onChange(of: session.phase == .new) { if session.phase == .new { follow = true } }
            Divider()
            composer.padding()
        }
        .navigationTitle(agent ? "Temporary agent" : "Temporary chat")
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Close") { dismiss() } }
            if session.active {
                ToolbarItem(placement:.destructiveAction) { Button("End & delete",role:.destructive) { end() } }
            }
        }
        .task(id:session.phase == .new) { if session.phase == .new { await readStatus() } }
        .task(id:socket.map { ObjectIdentifier($0) }) {
            // presence keeps it alive; Core ends a session that goes quiet for 30 seconds
            while socket != nil && !Task.isCancelled {
                send(["type":"presence"])
                try? await Task.sleep(for:.seconds(5))
            }
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for:.seconds(1))
            }
        }
        .onChange(of:scene) { _,value in if value == .background { end() } }
        .onDisappear { end() }
        .sheet(isPresented:$privacy) { NavigationStack { privacySheet } }
    }

    @ViewBuilder private var content: some View {
        if session.phase == .ended {
            Text("Temporary session ended").font(.title2.bold())
            Text("Content has been cleared from this screen. Disconnected workers expire within 30 seconds. Text you copied or shared stays outside this session.")
                .foregroundStyle(.secondary)
            Button("New temporary session") { session.again() }.buttonStyle(.borderedProminent)
        } else if session.transcript.posts.isEmpty {
            Label(agent ? "What would you like to work on?" : "What’s on your mind?",systemImage:"timer").font(.title2.bold())
            Text(agent ? "An agent writes code, runs commands and works with files in a temporary workspace."
                       : "Ask, explore or think out loud. This conversation stays out of your history.")
                .foregroundStyle(.secondary)
            Text("Deletes when you leave this screen or the app, or 10 minutes after work stops.").font(.footnote).foregroundStyle(.secondary)
            if agent { Text("No internet, saved memory, projects or connected apps.").font(.footnote).foregroundStyle(.secondary) }
            Text("Temporary sessions skip automatic titles, memory processing and tool labels.").font(.footnote).foregroundStyle(.secondary)
        } else {
            ForEach(session.transcript.posts) { post in
                PostView(api:workspace.api,post:post)
                    .frame(maxWidth:.infinity,alignment:post.role == "user" ? .trailing : .leading)
            }
            // Its formulas stay out of the app-wide render cache, so nothing of them outlives the session.
            .environment(\.cachesMath,false)
        }
    }

    @ViewBuilder private var composer: some View {
        VStack(alignment:.leading,spacing:8) {
            if session.active {
                HStack(spacing:8) {
                    if session.running || session.phase == .starting { ProgressView().controlSize(.small) }
                    Text(session.line(now:now)).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("temporary-status")
                    Spacer()
                    Text(session.harness == "pi" ? "Pi" : "DSH").font(.caption)
                }
            }
            if session.phase == .new {
                Picker("Mode",selection:$session.mode) {
                    Text("Chat").tag("chat")
                    Text("Agent").tag("agent")
                }.pickerStyle(.segmented)
                HStack {
                    Picker("Engine",selection:$session.harness) {
                        Text("Pi").tag("pi")
                        if !session.piOnly { Text("DSH").tag("dsh") }
                    }.pickerStyle(.segmented)
                    settingsMenu
                }
                if session.enabled == false && session.notice.isEmpty {
                    Text("Temporary sessions are not enabled on this server yet.").font(.footnote)
                }
                Button(agent ? "Start agent" : "Start chat") { connect() }
                    .buttonStyle(.borderedProminent).frame(maxWidth:.infinity,alignment:.trailing)
                    .disabled(session.enabled != true || session.model.isEmpty)
            } else if session.phase != .ended {
                HStack(alignment:.bottom) {
                    TextField(agent ? "Describe a task for the agent" : "Message for this session only",text:$session.draft,axis:.vertical)
                        .lineLimit(2...6).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        .disabled(session.phase != .ready)
                    if session.running {
                        Button("Stop",systemImage:"stop.circle.fill") { if let frame = session.stop() { send(frame) } }
                            .labelStyle(.iconOnly).font(.title2).disabled(session.stopping)
                    } else {
                        Button("Send",systemImage:"arrow.up.circle.fill") {
                            if let frame = session.prompt() { send(frame) }
                        }.labelStyle(.iconOnly).font(.title2)
                            .disabled(session.phase != .ready || session.overLimit != nil
                                      || session.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
                if let length = session.overLimit {
                    Text("A message can be up to \(TemporarySession.limit.formatted()) characters; this one has \(length.formatted()). Shorten it to send.")
                        .font(.footnote).foregroundStyle(.red).accessibilityIdentifier("temporary-limit")
                }
            }
            if !session.notice.isEmpty { Text(session.notice).font(.footnote) }
            Button("Temporary · Privacy & deletion",systemImage:"lock") { privacy = true }
                .font(.caption).frame(maxWidth:.infinity)
        }
    }

    private var settingsMenu: some View {
        Menu {
            HealthPicker(workspace: workspace, models: session.models, selection: Binding(get:{ session.model },set:{ session.choose($0) })) {
            }
            Picker("Reasoning",selection:$session.thinking) {
                ForEach(session.selected?.strings("thinkingLevels") ?? [],id:\.self) { Text($0.capitalized).tag($0) }
            }
        } label: {
            Text((session.selected?.text("label",session.model) ?? "Model").components(separatedBy:" · ")[0] + " · " + session.thinking.capitalized)
                .lineLimit(1)
        }
    }

    private var privacySheet: some View {
        Form {
            Text("Messages and workspace files stay in memory. Leaving this screen or the app deletes the session. Sessions expire ten minutes after work stops. A lost connection ends it within 30 seconds. There is no restore.")
            Text("Temporary agents have no internet, saved memory, projects or connected apps. Prompts still reach the configured model gateway and provider; their retention rules apply. Text you copy or share stays outside automatic deletion.")
        }
        .navigationTitle("Privacy & deletion")
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Got it") { privacy = false } } }
    }

    private func readStatus() async {
        do { session.status(try await workspace.api.call("/api/private/status")) }
        catch { if !Task.isCancelled { session.unavailable() } }
    }

    private func connect() {
        guard session.start() else { return }
        do {
            let task = try workspace.api.temporarySocket()
            socket = task
            task.resume()
            Task { await listen(task) }
        } catch { session.closed() }
    }

    private func listen(_ task: URLSessionWebSocketTask) async {
        while socket === task {
            do {
                let message = try await task.receive()
                guard socket === task else { return }
                guard case .string(let raw) = message else { throw CoreError("Unexpected frame.") }
                for reply in session.receive(try Record(data:Data(raw.utf8))) { send(reply) }
                if session.phase == .ended { drop() }
            } catch {
                guard socket === task else { return }
                drop()
                session.closed()
            }
        }
    }

    private func send(_ frame: [String:Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject:frame),
              let value = String(data:data,encoding:.utf8) else { return }
        socket.send(.string(value)) { _ in }
    }

    private func drop() {
        let task = socket
        socket = nil
        task?.cancel(with:.normalClosure,reason:nil)
    }

    /// End & delete, leaving the screen, or the app going to the background.
    private func end() {
        if let task = socket {
            socket = nil
            task.send(.string(#"{"type":"end"}"#)) { _ in task.cancel(with:.normalClosure,reason:nil) }
        }
        session.end()
    }
}
