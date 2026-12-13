// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// "What <coworker> may do": its own rules, each a choice on its row. Autonomy, limits, logins and exceptions stay on the web.
struct CoworkerAccess: View {
    let workspace: Workspace
    let id: String
    @State private var access = Record()
    @State private var problem: String?
    @State private var busy = false
    @State private var asking: (line: Record, choice: AccessChoice)?
    private static let order = ["chat_post","room_post","personal_share","unprompted_post","other_project","web_content","code_work",
                                "unprompted_code","write_files","save_files","decide"]
    private static let rows = ["chat_post":"Post in your chats","room_post":"Post in group chats","personal_share":"Include your personal material",
        "unprompted_post":"Post things it starts on its own","other_project":"Use material from your other projects",
        "web_content":"Act after reading web pages","code_work":"Work on your computers","unprompted_code":"Computer work it starts on its own",
        "write_files":"Change project files","save_files":"Save files without your review","decide":"Decide instead of asking you"]
    private var name: String { access.object("coworker").text("name","Coworker") }
    private var lines: [Record] {
        Self.order.compactMap { p in access.records("lines").first { $0.text("permission") == p } }
    }

    var body: some View {
        List {
            Problem(text:problem)
            if access.fields.isEmpty && problem == nil { ProgressView() }
            if !access.fields.isEmpty {
                Section {
                    Text(name).font(.headline)
                    if !access.object("coworker").text("projectName").isEmpty { Text(access.object("coworker").text("projectName")).font(.caption) }
                    if access.object("autonomy").object("effective").flag("on") {
                        Text("\(name) is fully autonomous: these rows don’t ask while it lasts. Turn it off in Access on the web.").font(.callout)
                    }
                }
                Section {
                    ForEach(Array(lines.enumerated()),id:\.offset) { _, line in row(line) }
                    if lines.contains(where: { $0.fields["applies"] as? Bool == false }) {
                        Text("Only Atlas can post in your chats and work on your computers for now.").font(.caption)
                    }
                } header: { Text("What \(name) may do") } footer: { Text("What \(name) may do without asking you.") }
            }
        }
        .navigationTitle("Access")
        .disabled(busy)
        .task { await load() }.refreshable { await load() }
        .confirmationDialog("Allow without asking?",isPresented:Binding(get:{asking != nil},set:{ if !$0 { asking = nil } }),titleVisibility:.visible) {
            Button("Allow") { if let asking { write(asking.line,asking.choice,confirmed:true) } }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("\(name) may \((Self.rows[asking?.line.text("permission") ?? ""] ?? "do this").lowercased()) without asking you first. You can change it here at any time.")
        }
    }

    @ViewBuilder private func row(_ line: Record) -> some View {
        let permission = line.text("permission")
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(Self.rows[permission] ?? TaskWords.words(permission))
                Spacer()
                if line.fields["applies"] as? Bool == false { Text("Not available").font(.caption).foregroundStyle(.secondary) }
                else {
                    Menu(line.text("label",value(permission,line.text("setting")))) {
                        let choices = options(permission)
                        ForEach(choices.indices,id:\.self) { i in Button(choices[i].0) { choose(line,choices[i].1) } }
                    }.accessibilityIdentifier("access-" + permission)
                }
            }
            if !line.text("because").isEmpty { Text(line.text("because")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func value(_ permission: String, _ setting: String) -> String {
        options(permission).first { $0.1.policy == setting && ($0.1.until ?? "forever") == "forever" }?.0 ?? TaskWords.words(setting)
    }

    private func options(_ permission: String) -> [(String,AccessChoice)] {
        let words: [String] = switch permission {
        case "decide": ["Wait for me","Decide for 1 hour","Decide today","Always decide and tell me","Don't allow"]
        case "save_files": ["Ask before saving","Save without review for 1 hour","Save without review today","Always save without review","Don't save files"]
        default: ["Ask every time","Allow for 1 hour","Allow today","Allow always","Don't allow"]
        }
        return [(words[0],AccessChoice("ask")),(words[1],AccessChoice("allow",until:"hour")),(words[2],AccessChoice("allow",until:"today")),
                (words[3],AccessChoice("allow",until:"forever")),(words[4],AccessChoice("deny")),("Use the default",AccessChoice("inherit"))]
    }

    private func choose(_ line: Record, _ choice: AccessChoice) {
        if choice.policy == "allow" && !line.text("confirm").isEmpty { asking = (line,choice) } else { write(line,choice,confirmed:false) }
    }

    private func write(_ line: Record, _ choice: AccessChoice, confirmed: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await choice.change(for:line,coworker:id,confirmed:confirmed).send(using:workspace.api)
                await load()
            } catch { let text = error.localizedDescription; await load(); problem = text }
        }
    }

    private func load() async {
        do { access = try await workspace.api.call("/api/access/coworkers/\(id)"); problem = nil }
        catch { problem = error.localizedDescription }
    }
}
