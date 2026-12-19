// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A Code session's own page, as the web's session line, Session details, message delivery, Stop and Changes drawer
/// show it: the computer and its connection, the folder, the terminal command, who has control, what each message waits
/// for, and Stop, which needs no control.
struct CodeSessionView: View {
    let workspace: Workspace
    let chat: Record
    @State private var names: CodeNames?
    @State private var fetched: Record?
    @State private var commands: [Record] = []
    @State private var confirmed = Set<String>()
    @State private var running = false
    @State private var deviceStop = false
    /// Numbered reads against Retry and Dismiss: an acted-on row stays hidden until a read begun after the action comes back.
    @State private var reads = SessionReads()
    @State private var history: String?
    @State private var failure: String?
    @State private var texts: [String: String] = [:]
    @State private var dismissing: Record?
    @State private var stopping = false
    @State private var stopped: (text: String, confirmed: Bool)?
    @State private var copied = false
    @State private var activity = ScreenActivity()

    /// Socket frames keep the workspace's copy current; the page decides by it or its own read, whichever is newer.
    private var socket: Record? { workspace.chats.first { $0.id == chat.id } }
    private var live: Record { CodeSession.newer(socket, fetched) ?? chat }
    private var known: CodeNames { names ?? CodeNames(devices: workspace.devices, workspaces: workspace.folders, named: false) }
    /// A change on the socket's copy reads the session again.
    private var refreshKey: String {
        let source = socket ?? chat, ex = source.execution
        return [source.text("status"), CodeSession.connection(ex), String(ex.number("controllerRevision") ?? -1),
                String(ex.object("queue").number("ahead") ?? -1), ex.flag("stopUnconfirmed") ? "stop" : "", source.text("updatedAt")].joined(separator: "|")
    }

    var body: some View {
        let session = live, ex = session.execution
        let details = CodeSessionDetails(chat: session, names: known, client: workspace.controller)
        let device = known.deviceName(ex)
        let rows = CodeSession.delivery(commands, confirmed: confirmed, connection: details.connection, device: device, folder: details.folder,
                                        bootWaiting: ex.object("liveBoot").flag("resumeRequired")).filter { !reads.hides($0.id) }
        let canStop = CodeSession.canStop(session, running: running || (workspace.selected == session.id && workspace.timeline.running),
                                          stopUnconfirmed: deviceStop, historyUnavailable: history != nil, rows: rows)
        List {
            if let failure { Text(failure).foregroundStyle(.red) }
            if let problem = activity.problem { Text(problem).foregroundStyle(.red) }
            notices(session, details: details, device: device)
            Section("Computer") {
                HStack(alignment: .firstTextBaseline) {
                    Label(details.device, systemImage: "laptopcomputer").font(.headline)
                    Spacer()
                    SessionPill(text: details.connectionLabel.text, tone: details.connectionLabel.tone)
                }.accessibilityElement(children: .combine)
                TimelineView(.everyMinute) { context in
                    Text([details.environment, CodeSession.lastConfirmed(ex.text("lastConfirmedAt"), now: context.date),
                          details.connection == "revoked" ? "Its work and questions here have ended." : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let queue = details.queue { SessionRow(icon: "hourglass", title: queue.chip, detail: queue.detail) }
                HStack {
                    SessionRow(icon: "keyboard", title: details.controller, tone: details.otherHolds ? CodeTone.warn : nil,
                               detail: details.otherHolds ? "Your messages wait until you take control. Stopping and answering do not need it." : nil)
                    Spacer()
                    if !session.managed && workspace.canControl(session) {
                        Button(details.mine ? "Return control" : "Take control") { Task { await workspace.control(session, take: !details.mine) } }
                            .buttonStyle(.bordered).disabled(workspace.busy)
                    }
                }
            }
            Section("Folder") {
                SessionRow(icon: "folder", title: details.folder, detail: details.path, mono: true)
                SessionRow(icon: "arrow.triangle.branch", title: details.mode,
                           detail: [details.branch.map { "Branch " + $0 }, details.base.map { "Base " + $0 }].compactMap { $0 }.joined(separator: " · "))
                HStack {
                    SessionRow(icon: "terminal", title: "Continue in a terminal", detail: details.resume, mono: true)
                    Spacer()
                    Button(copied ? "Copied" : "Copy") { copyText(details.resume); copied = true }
                        .buttonStyle(.borderless).accessibilityIdentifier("code-session-copy-resume")
                }
            }
            if !rows.isEmpty {
                Section {
                    if !session.managed && !session.archived {
                        QueueReviewButton(workspace: workspace, chat: session, commands: commands) {
                            reads.acted()
                            await load()
                            await workspace.load(chat.id)
                        }
                    }
                    ForEach(rows) { delivery($0) }
                } header: {
                    Text("Message delivery · \(rows.count)" + (rows.contains { $0.review } ? " · review needed" : "")).textCase(nil)
                }
            }
            Section {
                NavigationLink { FileInspector(workspace: workspace, chat: session) } label: {
                    Label("Files and changes", systemImage: "doc.text.magnifyingglass")
                }
                if canStop {
                    Button("Stop", systemImage: "stop.circle", role: .destructive) { stopping = true }
                        .accessibilityIdentifier("code-session-stop")
                }
            } footer: {
                if canStop { Text("Stop doesn’t need control.") }
            }
            Section {
                NavigationLink("Atlas in this session") { AtlasSession(workspace:workspace,chat:chat) }
                WebFallbackButton(workspace: workspace, page: .codeChat(chat.id))
            }
        }
        .navigationTitle("Code session")
        .disabled(activity.busy)
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } } }
        .refreshable { await load() }
        .task(id: refreshKey) {
            await load()
            // a message the computer has not confirmed: read again until it is
            while !Task.isCancelled && CodeSession.delivery(commands, confirmed: confirmed, connection: "online", device: nil, folder: nil).contains(where: { $0.waiting }) {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { await load() }
            }
        }
        .confirmationDialog("Stop this session?", isPresented: $stopping, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { stop() }
        } message: {
            Text("Running work on \(details.device) stops now and waiting messages are cancelled. Nothing is deleted.")
        }
        .confirmationDialog("Dismiss this message?", isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }),
                            titleVisibility: .visible, presenting: dismissing) { command in
            Button("Dismiss", role: .destructive) { recover(.dismiss, command) }
        } message: { _ in Text("It won’t be sent. Retry after review sends it again instead.") }
    }

    @ViewBuilder private func notices(_ session: Record, details: CodeSessionDetails, device: String?) -> some View {
        let ex = session.execution, boot = ex.object("liveBoot")
        let banner = CodeSession.reconnectBanner(connected: workspace.connected, connection: details.connection,
                                                 lastConfirmedAt: ex.text("lastConfirmedAt"), device: device)
        if boot.flag("resumeRequired") || history != nil || banner != nil || ex.flag("stopUnconfirmed") || stopped != nil {
            Section {
                if boot.flag("resumeRequired") {
                    SessionNotice(title: "Paused for a new boot", detail: "History is kept; earlier commands are not sent again.", tone: .warn)
                    if (try? CodeSession.resumeBoot(session)) != nil {
                        Button("Continue on this boot") { resumeBoot(session) }.accessibilityIdentifier("code-session-resume-boot")
                    } else {
                        Text("Approve the USB’s current boot and wait for it to connect first.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let history { SessionNotice(title: "History unavailable", detail: history + " Any displayed history is the last saved copy.", tone: .error) }
                if let banner { SessionNotice(title: banner.title, detail: banner.detail, tone: banner.tone) }
                if ex.flag("stopUnconfirmed") {
                    SessionNotice(title: "Stop not confirmed",
                                  detail: "\(device ?? "The device") has not acknowledged the stop, so its processes may still run. It is sent again when the device is back.")
                }
                if let stopped { SessionNotice(title: stopped.text, detail: "", tone: stopped.confirmed ? .ok : .warn) }
            }
        }
    }

    private func delivery(_ row: DeliveryRow) -> some View {
        let state = row.review ? (row.command.text("state") == "failed" ? "Failed" : "Needs review") : "Waiting"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: texts[row.id] ?? row.command.text("text", "Message")).lineLimit(texts[row.id] == nil ? 2 : nil).textSelection(.enabled)
                Spacer()
                SessionPill(text: state, tone: row.tone)
            }
            if row.label != state { Text(row.label).font(.caption).foregroundStyle(.secondary) }
            if let note = row.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 16) {
                if texts[row.id] == nil { Button("Read message") { read(row.command) } }
                if row.retry && HeldQueue(commands,chat:chat.id) == nil { Button("Retry after review") { recover(.retry, row.command) } }
                if row.review && (row.command.text("state") == "failed" || HeldQueue(commands,chat:chat.id) == nil) { Button("Dismiss", role: .destructive) { dismissing = row.command } }
            }.buttonStyle(.borderless).font(.callout)
        }.accessibilityIdentifier("code-delivery-" + row.id)
    }

    private func load() async {
        if names == nil, let reply = try? await workspace.api.call("/api/code/names") { names = CodeNames(reply) }
        let read = reads.begin()
        do {
            let detail = try await workspace.api.call("/api/chats/\(chat.id)", query: ["limit": "40"])
            guard !Task.isCancelled, detail.object("chat").id == chat.id, reads.finish(read) else { return }
            fetched = detail.object("chat")
            commands = detail.records("commands")
            confirmed = Set(detail.records("messages").map { $0.object("message").text("commandId") }.filter { !$0.isEmpty })
            running = detail.object("run").flag("running")
            deviceStop = detail.object("run").object("device").flag("stopUnconfirmed")
            history = nil
            failure = nil
        } catch {
            guard !Task.isCancelled, reads.fresh(read) else { return }
            if let reason = CodeSession.historyUnavailable(error) { history = reason }
            else if (error as? CoreError)?.status == 401 { workspace.report(error) }
            else { failure = error.localizedDescription }
        }
    }

    private func read(_ command: Record) {
        activity.run {
            let reply = try await DeliveryAction.read.change(for: command, in: chat.id).send(using: workspace.api)
            texts[command.id] = reply.text("text", command.text("text"))
        }
    }

    /// Done or not, the row goes until a read begun after the request ended: a retry whose answer was lost may have been sent.
    private func recover(_ action: DeliveryAction, _ command: Record) {
        guard !reads.hides(command.id) else { return }
        reads.act(on: command.id)
        activity.run {
            do { _ = try await action.change(for: command, in: chat.id).send(using: workspace.api); reads.acted() }
            catch { reads.acted(); await load(); throw error }
            await load()
            await workspace.load(chat.id)
        }
    }

    /// Stop goes out without control; what the device answered shows here, and the messages it cleared return to the composer.
    private func stop() {
        let session = live, device = known.deviceName(session.execution)
        activity.run {
            let reply = try await CodeSession.stop(session).send(using: workspace.api)
            stopped = CodeSession.stopOutcome(reply.text("stop"), device: device) ?? (text: "Stopped", confirmed: true)
            let back = (reply.strings("steering") + reply.strings("followUp")).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !back.isEmpty { workspace.queueDraft(session, text: back.joined(separator: "\n\n")) }
            await load()
            await workspace.load(chat.id)
        }
    }

    private func resumeBoot(_ session: Record) {
        activity.run {
            _ = try await CodeSession.resumeBoot(session).send(using: workspace.api)
            await load()
        }
    }
}

/// The session's changes (its current or last period in its folder) with who made them; each opens its numbered diff.
struct CodeChangesView: View {
    let workspace: Workspace
    let chat: Record
    @State private var response: Record?
    @State private var failure: String?

    var body: some View {
        List {
            if let failure {
                Text(failure).foregroundStyle(.red)
                Button("Retry") { Task { await fetch() } }
            } else if let response {
                let changes = response.object("changes")
                if changes.fields.isEmpty {
                    Text("No changes yet: the session has not worked in its folder.").foregroundStyle(.secondary)
                } else {
                    let files = changes.records("files")
                    Section {
                        if files.isEmpty { Text("Nothing changed.").foregroundStyle(.secondary) }
                        ForEach(files.indices, id: \.self) { index in
                            let file = files[index]
                            NavigationLink {
                                CodeDiffView(workspace: workspace, chat: chat.id, path: file.text("path"))
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: file.text("path")).font(.callout.monospaced())
                                    Text([CodeSession.changeLabel(file.text("change"), from: file.text("from")), CodeSession.attribution(file.text("by"))]
                                        .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }.accessibilityIdentifier("code-change-" + file.text("path"))
                        }
                        if let more = changes.number("more"), more > 0 { Text("\(more) more not listed.").font(.caption).foregroundStyle(.secondary) }
                    } header: { Text(CodeSession.changesHeader(changes)).textCase(nil) }
                }
            } else { ProgressView() }
        }
        .refreshable { await fetch() }
        .toolbar { Button("Refresh changes", systemImage: "arrow.clockwise") { Task { await fetch() } } }
        .task { await fetch() }
    }

    private func fetch() async {
        do {
            let reply = try await workspace.api.call("/api/code/sessions/\(chat.id)/changes")
            if !Task.isCancelled { response = reply; failure = nil }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
            if (error as? CoreError)?.status == 401 { workspace.report(error) }
        }
    }
}

/// One file's diff a page at a time, with old and new line numbers.
private struct CodeDiffView: View {
    let workspace: Workspace
    let chat: String
    let path: String
    @State private var page = 0
    @State private var response: Record?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
                if let response { Text(CodeSession.diffSummary(response)).font(.caption).foregroundStyle(.secondary) }
                if let count = response?.number("pages"), count > 1 {
                    HStack {
                        Button("Previous", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                        Text("Page \(page + 1) of \(count)").font(.caption)
                        Button("Next", systemImage: "chevron.right") { page += 1 }.disabled(page + 1 >= count)
                    }.buttonStyle(.borderless)
                }
            }.padding()
            Divider()
            content
            Spacer(minLength: 0)
        }
        .navigationTitle(path.split(separator: "/").last.map(String.init) ?? path)
        .task(id: page) { await fetch() }
    }

    @ViewBuilder private var content: some View {
        if let failure {
            VStack(alignment: .leading) {
                Text(failure).foregroundStyle(.red)
                Button("Retry") { Task { await fetch() } }
            }.padding()
        } else if let response {
            let rows = CodeSession.diffRows(response.records("hunks"))
            if let note = CodeSession.diffEmpty(response, rows: rows.count) {
                Text(note).foregroundStyle(.secondary).padding()
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows.indices, id: \.self) { line(rows[$0]) }
                    }.padding(.vertical, 6)
                }.font(.system(.caption, design: .monospaced))
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }

    private func line(_ row: DiffRow) -> some View {
        HStack(spacing: 8) {
            Text(row.old.map { String($0) } ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(row.new.map { String($0) } ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
            Text(row.kind == .add ? "+" : row.kind == .del ? "−" : " ")
            Text(verbatim: row.text.isEmpty ? " " : row.text).fixedSize()
        }
        .padding(.trailing, 12)
        .foregroundStyle(row.kind == .hunk || row.kind == .meta ? Color.secondary : Color.primary)
        .background(row.kind == .add ? Color.green.opacity(0.15) : row.kind == .del ? Color.red.opacity(0.15) : Color.clear)
    }

    private func fetch() async {
        response = nil
        failure = nil
        do {
            let reply = try await workspace.api.call("/api/code/sessions/\(chat)/diff", query: ["path": path, "page": String(page)])
            if !Task.isCancelled { response = reply }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
            if (error as? CoreError)?.status == 401 { workspace.report(error) }
        }
    }
}

private func toneColor(_ tone: CodeTone) -> Color {
    switch tone {
    case .ok: return .green
    case .warn: return .orange
    case .error: return .red
    case .neutral: return .secondary
    }
}

private struct SessionPill: View {
    let text: String
    let tone: CodeTone
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 2)
            .background(toneColor(tone).opacity(0.18), in: Capsule()).foregroundStyle(toneColor(tone))
    }
}

/// An icon, a line and its detail underneath.
private struct SessionRow: View {
    let icon: String
    let title: String
    var tone: CodeTone? = nil
    var detail: String? = nil
    var mono = false
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(tone.map(toneColor) ?? Color.primary)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(mono ? .caption.monospaced() : .caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        } icon: { Image(systemName: icon) }
    }
}

private struct SessionNotice: View {
    let title: String
    var detail = ""
    var tone: CodeTone = .warn
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: {
            Image(systemName: tone == .ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(toneColor(tone))
        }
    }
}
