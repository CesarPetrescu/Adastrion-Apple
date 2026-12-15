// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AdastrionClient

/// A Reach task's proposed posts, one card each: where it goes, its state, and the exact text with its answers below it.
/// The tapped post opens expanded. The answers sit after the whole text, so approving means scrolling past all of it.
struct ReachReview: View {
    let workspace: Workspace
    let task: String
    var tapped: String?
    /// The posts and the cards answered since the last read (they offer nothing until a fresh read comes back).
    @State private var cards = ReachCards()
    @State private var open: Set<String> = []
    @State private var problem: String?
    @State private var busy = false
    @State private var remembering: (offer:AtlasOffer,post:Record)?
    @State private var asking: (answer: ReachAnswer, post: Record)?

    var body: some View {
        List {
            Problem(text:problem)
            if cards.posts == nil && problem == nil { ProgressView() }
            if cards.posts?.isEmpty == true { ContentUnavailableView("No posts wait for you",systemImage:"checkmark.circle") }
            ForEach(cards.posts ?? []) { card($0) }
        }
        .navigationTitle("Proposed posts")
        .disabled(busy)
        .task { if let tapped { open.insert(tapped) }; await load() }
        .refreshable { await load() }
        .confirmationDialog(asking.map { question($0.answer,$0.post) } ?? "",isPresented:Binding(get:{asking != nil},set:{ if !$0 { asking = nil } }),
                            titleVisibility:.visible,presenting:asking) { ask in
            Button(ask.answer.label,role:ask.answer == .dontAllowHere ? .destructive : nil) { answer(ask.answer,ask.post) }
            Button("Cancel",role:.cancel) {}
        } message: { ask in Text(consequence(ask.answer,ask.post)) }
        .confirmationDialog(remembering?.offer.label ?? "",isPresented:Binding(get:{ remembering != nil },set:{ if !$0 { remembering = nil } }),
                            titleVisibility:.visible,presenting:remembering) { choice in
            Button("Allow and send") { answer(.allowOnce,choice.post,offer:choice.offer) }
            Button("Cancel",role:.cancel) {}
        } message: { choice in Text(choice.offer.detail) }
        .webFallback(workspace,.task(task))
    }

    @ViewBuilder private func card(_ post: Record) -> some View {
        let target = post.object("target"), code = post.object("code")
        let meta = [target.text("projectName"),code.text("folder"),(target.number("audienceCount") ?? 0) > 1 ? "\(target.number("audienceCount") ?? 0) people" : ""]
        Section {
            HStack(alignment:.firstTextBaseline) {
                VStack(alignment:.leading,spacing:2) {
                    Text(header(post)).font(.headline)
                    if !meta.joined().isEmpty { Text(meta.filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                pill(post)
            }
            DisclosureGroup(isExpanded:Binding(get:{ open.contains(post.id) },set:{ if $0 { open.insert(post.id) } else { open.remove(post.id) } })) {
                if !post.strings("changed").isEmpty {
                    Label("This changed, review again: " + post.strings("changed").joined(separator:" · "),systemImage:"exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
                if code.flag("personHasControl") { Text("You have control of \(target.text("title","this session")).").font(.caption.bold()) }
                Text(verbatim:ReachText.shown(post.text("text"))).font(.system(.callout,design:.monospaced))
                    .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityIdentifier("reach-text-" + post.id)
                Text(counts(post)).font(.caption2).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.trailing)
                if !post.text("alsoAsks").isEmpty { Label(post.text("alsoAsks"),systemImage:"at").font(.callout.bold()) }
                if !post.object("decision").text("because").isEmpty { Text(post.object("decision").text("because")).font(.caption) }
                ForEach(post.object("decision").records("gates").map { $0.text("label") }.filter { !$0.isEmpty && $0 != post.object("decision").text("because") },id:\.self) {
                    Text("· " + $0).font(.caption).foregroundStyle(.orange)
                }
                ForEach(cards.offered(post),id:\.self) { answer in
                    Button(answer.label,role:[ReachAnswer.decline,.dontAllowHere,.cancel].contains(answer) ? .destructive : nil) {
                        if [ReachAnswer.giveControlAndRun,.giveControl,.dontAllowHere].contains(answer) { asking = (answer,post) } else { self.answer(answer,post) }
                    }.accessibilityIdentifier("reach-\(answer)-" + post.id)
                }
                if !cards.answered.contains(post.id) {
                    ForEach(AtlasOffer.choices(post)) { offer in
                        Button(offer.label) { remembering = (offer,post) }
                    }
                }
                if cards.answered.contains(post.id) {
                    Label("Answered. Pull to refresh if this doesn't update.",systemImage:"clock").font(.caption).foregroundStyle(.secondary)
                } else if !cards.offered(post).isEmpty {
                    Text(post.text("capability") == "code_work" ? "Runs this in \(target.text("title","the session")). Commands run right away with your account's rights." : "Sends this message once.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                DisclosureGroup("Details") {
                    LabeledContent("Package",value:String(post.text("digest").prefix(12)) + "…")
                    LabeledContent("Carries",value:carries(post))
                    if !post.object("review").text("outcome").isEmpty { LabeledContent("Reviewer",value:TaskWords.words(post.object("review").text("outcome"))) }
                    if let ends = ISOTime.date(post.text("expiresAt")) { LabeledContent("Dropped without an answer",value:ends.formatted(date:.abbreviated,time:.shortened)) }
                }.font(.caption)
            } label: {
                Text(open.contains(post.id) ? "Exact text" : String(ReachText.shown(post.text("text")).prefix(80))).lineLimit(1).font(.callout)
            }
        }
    }

    private func header(_ post: Record) -> String {
        let who = post.text("coworkerName","Atlas"), target = post.object("target"), device = post.object("code").text("deviceName")
        if post.text("capability") == "code_work" { return "\(who) wants to work in \(target.text("title","a session"))" + (device.isEmpty ? "" : " on " + device) }
        return "\(who) wants to post in \(target.text("title","a chat"))"
    }

    private func pill(_ post: Record) -> some View {
        let state = post.text("state"), control = post.text("waitReason") == "human_control" && state != "pending_approval"
        let words = cards.answered.contains(post.id) ? "Answered" : control ? "Waits for your control" : ["pending_approval":"Needs you","admitted":"Allowed","approved":"Allowed","sending":"Sending"][state] ?? TaskWords.words(state)
        let color: Color = cards.answered.contains(post.id) ? .secondary : control || state == "pending_approval" ? .orange : state == "sent" ? .green : ["refused","failed"].contains(state) ? .red
            : ["declined","revoked","expired"].contains(state) ? .secondary : .blue
        return Text(words).font(.caption.weight(.semibold)).padding(.horizontal,8).padding(.vertical,2)
            .background(color.opacity(0.18),in:Capsule()).foregroundStyle(color)
            .accessibilityIdentifier("reach-state-" + post.id)
    }

    private func counts(_ post: Record) -> String {
        let lines = post.number("lines") ?? 0, bytes = post.number("bytes") ?? 0
        return "\(lines) \(lines == 1 ? "line" : "lines") · \(bytes) \(bytes == 1 ? "byte" : "bytes")"
    }

    private func carries(_ post: Record) -> String {
        let carried = post.object("carried")
        let parts = (carried.flag("personal") ? ["your personal material"] : []) + carried.records("projects").map { $0.text("name") }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Only this message" : parts.joined(separator:", ")
    }

    private func question(_ answer: ReachAnswer, _ post: Record) -> String {
        let title = post.object("target").text("title","this place")
        return answer == .dontAllowHere ? "Decline, and don't allow posts in \(ReachAnswer.place(post))?" : "Give control of \(title) to Atlas for one run?"
    }
    private func consequence(_ answer: ReachAnswer, _ post: Record) -> String {
        let title = post.object("target").text("title","this place")
        return answer == .dontAllowHere ? "This post is declined, and \(post.text("coworkerName","Atlas")) may no longer post in \(ReachAnswer.place(post)). You can change this in Access rules."
            : "Runs this in \(title). Commands run right away with your account's rights."
    }

    private func answer(_ answer: ReachAnswer, _ post: Record, offer:AtlasOffer? = nil) {
        // a card answered since the last read (a dialog left open, say) never sends again
        guard cards.offered(post).contains(answer) else { return }
        busy = true
        Task {
            var failure: String?
            do {
                let key = UUID().uuidString
                let changes = try offer?.changes(post:post,key:key) ?? [answer.change(post,key:key)]
                cards.sent(post.id)
                for change in changes {
                    guard workspace.signedIn() else { return }
                    _ = try await change.send(using:workspace.api)
                }
            }
            catch let error as CoreError where error.code == "consent_stale" { cards.refused(post.id); failure = "This changed, review again." }
            catch let error as CoreError where (400..<500).contains(error.status) { cards.refused(post.id); failure = error.localizedDescription }
            catch { failure = error.localizedDescription }
            await load()
            if let failure { problem = failure }
            busy = false
        }
    }

    private func load() async {
        let read = cards.begin()
        do {
            let next = try await workspace.api.reachPosts(task:task,keep:[tapped].compactMap { $0 } + (cards.posts ?? []).map(\.id))
            if cards.apply(next,read:read) { problem = nil }
        } catch { if cards.current(read) { problem = error.localizedDescription } }
    }
}
