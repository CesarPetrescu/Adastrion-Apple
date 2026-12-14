// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A short state at a row's end: green allows or is on, orange asks or limits, red never.
struct StatePill: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        Text(text).font(.caption.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.15), in: Capsule()).foregroundStyle(tint)
    }

    private static let tints: [String: Color] = ["allow": .green, "on": .green, "active": .green, "ask": .orange, "limit": .orange,
                                                  "draining": .orange, "deny": .red, "down": .red]
    static func tint(_ value: String) -> Color { tints[value] ?? .secondary }
}

/// A row's title with a short second line.
struct RowTitle: View {
    let title: String
    var detail = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// One Access page: its answer, its writes (each reloads it), and the confirmation a write may need first.
@MainActor @Observable
final class AccessPage {
    let activity = Activity()
    let path: String
    var data: Record?
    var asking: (title: String, message: String, action: AccessAction)?
    init(_ path: String) { self.path = path }

    func load(_ workspace: Workspace, keeping: Bool = false) async {
        await activity.run(keeping: keeping) { data = try await workspace.api.call(path) }
    }

    func send(_ workspace: Workspace, _ action: AccessAction, _ message: String = "Saved") {
        asking = nil
        Task {
            await activity.run(message) { _ = try await action.change().send(using: workspace.api) }
            await load(workspace, keeping: true)
        }
    }

    /// Sends the action, or asks first when it needs the person's confirmation.
    func choose(_ workspace: Workspace, needs: Bool, title: String, message: String, _ make: (Bool) -> AccessAction) {
        if needs { asking = (title, message, make(true)) } else { send(workspace, make(false)) }
    }

    /// A rule line of this page: account defaults when `scope` is nil.
    func line(_ workspace: Workspace, _ line: Record, _ option: String, scope: [String: String]?, coworker: [String: String]? = nil) {
        let title = AccessAction.titles[line.text("permission")] ?? "This"
        let standing = AccessAction.standing(line, scope: scope, coworker: coworker)
        choose(workspace, needs: AccessAction.needsConfirmation(line, option: option, scope: scope, coworker: coworker),
               title: standing ? "Make this a standing permission?" : "Allow without asking?",
               message: standing ? Self.standingWords(option) : "\(title): agents do this without asking you. You can change it here at any time.") { confirmed in
            guard let scope else { return AccessAction.rule(line, option: option, confirmed: confirmed) }
            return AccessAction.place(line, scope: scope, coworker: coworker, option: option, confirmed: confirmed)
        }
    }

    func exception(_ workspace: Workspace, _ rule: Record, _ option: String) {
        let title = AccessAction.titles[rule.text("permission")] ?? "This"
        let scope = AccessAction.scope(of: rule), coworker = AccessAction.coworker(of: rule)
        let standing = AccessAction.standing(rule, scope: scope, coworker: coworker)
        choose(workspace, needs: AccessAction.needsConfirmation(rule, option: option, scope: scope, coworker: coworker),
               title: standing ? "Make this a standing permission?" : "Allow without asking?",
               message: standing ? Self.standingWords(option) : "\(title) in \(rule.text("name", "this place")): agents do this without asking you.") {
            .exception(rule, option: option, confirmed: $0)
        }
    }

    /// The page names the coworker and the computer; this names how long, as the web's confirmation does.
    static func standingWords(_ option: String) -> String {
        let until = ["allowHour": "For the next hour, w", "allowToday": "Until the end of today, w"][option] ?? "Until you change it, w"
        return until + "ork it starts on its own on this computer goes ahead when its review passes, without asking you, unless another rule of yours asks."
    }
}

extension View {
    /// Loads the page, reloads it on pull, keeps it still while a write runs, and asks the page's confirmations.
    func accessPage(_ page: AccessPage, _ workspace: Workspace) -> some View {
        disabled(page.activity.busy)
            .task { await page.load(workspace) }
            .refreshable { await page.load(workspace) }
            .confirmationDialog(page.asking?.title ?? "", isPresented: Binding(get: { page.asking != nil }, set: { if !$0 { page.asking = nil } }),
                                titleVisibility: .visible) {
                Button("Confirm") { if let action = page.asking?.action { page.send(workspace, action) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(page.asking?.message ?? "") }
    }
}

/// One Access line: its words, its state as a pill, and its choices in a menu.
struct AccessLineRow: View {
    let line: Record
    let choose: (String) -> Void
    var body: some View {
        let permission = line.text("permission")
        HStack {
            RowTitle(title: AccessAction.titles[permission] ?? permission, detail: line.text("because"))
            Spacer()
            if line.fields["applies"] as? Bool == false {
                StatePill(text: "Not available")
            } else {
                Menu {
                    if line.text("setting") == "inherit" || !line.object("inherit").text("label").isEmpty {
                        Button(line.object("inherit").text("label", "Use the default")) { choose("inherit") }
                    }
                    let options = AccessAction.options(permission)
                    ForEach(options.indices, id: \.self) { i in Button(options[i].label) { choose(options[i].value) } }
                } label: {
                    StatePill(text: line.text("label", line.text("setting")), tint: StatePill.tint(line.text("effective")))
                }
                .accessibilityIdentifier("access-" + permission)
            }
        }
    }
}

/// Rules of their own at places: each changed on its row or reset.
struct AccessRulesSection: View {
    let title: String
    let rules: [Record]
    let page: AccessPage
    let workspace: Workspace
    /// On one coworker's page: its id. Rules for every coworker are shown there, not changed.
    var coworker: String? = nil
    @State private var resetting: Record?

    var body: some View {
        if !rules.isEmpty {
            Section(title) {
                ForEach(rules, id: \.ruleKey) { rule in
                    let permission = rule.text("permission")
                    let options = AccessAction.options(permission)
                    let editable = AccessAction.editable(rule, onPageOf: coworker)
                    let pill = StatePill(text: options.first { $0.value == AccessAction.option(of: rule) }?.label ?? rule.text("policy"),
                                         tint: StatePill.tint(rule.object("answer").text("effective", rule.text("policy"))))
                    HStack {
                        RowTitle(title: AccessAction.titles[permission] ?? permission,
                                 detail: [rule.text("name"), editable ? rule.object("coworker").text("name") : "For every coworker · change it in Access",
                                          rule.object("limitedBy").text("words")].filter { !$0.isEmpty }.joined(separator: " · "))
                        Spacer()
                        if editable {
                            Menu {
                                ForEach(options.indices, id: \.self) { i in Button(options[i].label) { page.exception(workspace, rule, options[i].value) } }
                                Button("Reset", role: .destructive) { resetting = rule }
                            } label: { pill }
                        } else { pill }
                    }
                }
            }
            .confirmationDialog("Reset this rule?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }), titleVisibility: .visible) {
                Button("Reset", role: .destructive) { if let r = resetting { page.send(workspace, .reset([r]), "Reset") } }
            } message: { Text("It goes back to what is in force around it.") }
        }
    }
}

/// Fully autonomous, for all agents or one coworker (`coworker`, which may also follow your setting).
struct AccessAutonomyRow: View {
    let autonomy: Record
    let coworker: String?
    /// All agents are fully autonomous now.
    let allOn: Bool
    let page: AccessPage
    let workspace: Workspace

    var body: some View {
        HStack {
            RowTitle(title: coworker == nil ? "All agents fully autonomous" : "Fully autonomous",
                     detail: autonomy.object("effective").flag("on") ? "Acts without asking you while it lasts." : "")
            Spacer()
            Menu {
                if coworker != nil { Button(allOn ? "Use your setting (on)" : "Use your setting (off)") { choose("inherit") } }
                ForEach(AccessAction.autonomyOptions.indices, id: \.self) { i in
                    Button(AccessAction.autonomyOptions[i].1) { choose(AccessAction.autonomyOptions[i].0) }
                }
            } label: {
                StatePill(text: autonomy.text("label", autonomy.text("setting")), tint: autonomy.object("effective").flag("on") ? .green : .secondary)
            }
            .accessibilityIdentifier("access-autonomy")
        }
    }

    private func choose(_ option: String) {
        let kept = autonomy.number("keptAsks").map { "\($0) Ask and \(autonomy.number("keptDenies") ?? 0) Don't allow rules you set stay in force." } ?? ""
        page.choose(workspace, needs: AccessAction.autonomyNeedsConfirmation(option, allOn: allOn), title: "Turn fully autonomous on?",
                    message: "Agents post, work and save files without asking you until it ends. " + kept) {
            .autonomy(autonomy, coworker: coworker, option: option, confirmed: $0)
        }
    }
}

/// Tokens a day, posts and commands an hour: each a menu of amounts.
struct AccessCapRows: View {
    let caps: Record
    let coworker: String?
    let page: AccessPage
    let workspace: Workspace
    @State private var other: String?
    @State private var amount = ""

    var body: some View {
        ForEach(AccessAction.capTitles.indices, id: \.self) { i in
            let item = AccessAction.capTitles[i]
            let key = item.0, cap = caps.object(item.0)
            HStack {
                RowTitle(title: item.1, detail: cap.number("used").map { "\($0.formatted()) used" } ?? "")
                Spacer()
                Menu {
                    if coworker != nil { Button("Use your limit") { set(key, "inherit", nil) } }
                    ForEach(AccessAction.capChoices[key] ?? [], id: \.self) { n in Button(n.formatted()) { set(key, "limit", n) } }
                    Button("Unlimited") { set(key, "unlimited", nil) }
                    Button("Other amount…") { amount = ""; other = key }
                } label: {
                    StatePill(text: cap.text("label", cap.text("setting")), tint: cap.text("setting") == "unlimited" ? .secondary : .orange)
                }
                .accessibilityIdentifier("access-cap-" + key)
            }
        }
        .alert("Other amount", isPresented: Binding(get: { other != nil }, set: { if !$0 { other = nil } })) {
            TextField("Amount", text: $amount)
            Button("Save") { if let key = other { set(key, "limit", Int(amount.filter(\.isNumber))) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            let range = AccessAction.capRange[other ?? ""]
            Text(range.map { "\($0.lowerBound.formatted()) to \($0.upperBound.formatted())." } ?? "")
        }
    }

    private func set(_ key: String, _ setting: String, _ limit: Int?) {
        page.send(workspace, .cap(key, setting: setting, limit: limit, revision: caps.number("revision") ?? 0, coworker: coworker))
    }
}

extension Record {
    var ruleKey: String { text("id") }
    var lineKey: String { text("permission") }
}
