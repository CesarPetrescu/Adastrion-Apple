// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One answer to an Atlas Reach post. Each is sent with the post's id and the digest its card showed, and Core refuses a changed post.
public enum ReachAnswer: CaseIterable {
    case allowOnce, giveControlAndRun, runWhenDone, approveMyself, retryReview, decline, dontAllowHere, giveControl, cancel

    public var label: String {
        switch self {
        case .allowOnce: "Allow once"
        case .giveControlAndRun: "Give control and run once"
        case .runWhenDone: "Run when I'm done"
        case .approveMyself: "Approve myself"
        case .retryReview: "Retry the review"
        case .decline: "Decline"
        case .dontAllowHere: "Don't allow here"
        case .giveControl: "Give control to Atlas"
        case .cancel: "Cancel this run"
        }
    }

    /// The answers this app offers for a post, based on its state:
    /// - a Code post that was allowed and now waits for the person's control: hand control over, or cancel;
    /// - a card the reviewer could not check: approve it yourself, retry the review, or decline;
    /// - any other waiting card: allow once (or the two hand-over choices while the person holds control), decline,
    ///   or "don't allow here" when Core offers it.
    /// The "always" choices stay on the web.
    public static func offered(_ post: Record) -> [ReachAnswer] {
        let state = post.text("state")
        if post.text("waitReason") == "human_control" && state != "pending_approval" && !ended.contains(state) { return [.giveControl, .cancel] }
        guard state == "pending_approval" else { return [] }
        if post.object("review").text("outcome") == "unavailable" { return [.approveMyself, .retryReview, .decline] }
        let held = post.text("capability") == "code_work" && post.object("code").flag("personHasControl")
        return (held ? [.giveControlAndRun, .runWhenDone] : [.allowOnce]) + [.decline] + (deny(post) == nil ? [] : [.dontAllowHere])
    }

    /// The place "Don't allow here" covers, as Core writes it (the post's own level). A group chat's post covers the whole
    /// group chat and its threads, even when it was for one thread (as on the web, whose body is the same).
    public static func place(_ post: Record) -> String {
        let target = post.object("target")
        guard target.text("kind") == "room" else { return target.text("title", post.text("capability") == "code_work" ? "this session" : "this chat") }
        let group = target.text("title").components(separatedBy: " · ").first ?? ""
        return "the whole group chat " + (group.isEmpty ? "" : "“\(group)” ") + "and all its threads"
    }

    static let ended: Set<String> = ["sent", "declined", "refused", "revoked", "expired", "failed"]
    static func deny(_ post: Record) -> Record? { post.records("canRemember").first { $0.text("policy") == "deny" } }

    public func change(_ post: Record, key: String) throws -> Change {
        let digest = post.text("digest"), task = post.text("taskId")
        guard UUID(uuidString: post.id) != nil, Self.offered(post).contains(self) else { throw CoreError("This post no longer waits for that answer.") }
        switch self {
        case .giveControl, .cancel:
            return Change("/api/reach/posts/" + post.id + "/control", "POST", ["action": self == .cancel ? "cancel" : "give_control", "requestKey": key])
        case .approveMyself, .retryReview:
            guard !digest.isEmpty else { throw CoreError("This post has no package to approve.") }
            return Change("/api/reach/posts/" + post.id + "/review", "POST",
                          ["action": self == .retryReview ? "retry" : "approve_myself", "digest": digest, "requestKey": key])
        default:
            guard !digest.isEmpty, UUID(uuidString: task) != nil else { throw CoreError("This post has no package to approve.") }
            let decision = switch self {
            case .decline, .dontAllowHere: "decline"
            case .giveControlAndRun: "give_control_and_approve"
            case .runWhenDone: "approve_when_done"
            default: "approve"
            }
            var body: [String: Any] = ["decision": decision, "postId": post.id, "digest": digest, "requestKey": key]
            if self == .dontAllowHere, let offer = Self.deny(post) {
                body["remember"] = ["policy": "deny", "expectedRevision": offer.number("revision") ?? post.number("rememberRevision") ?? 0]
            }
            return Change("/api/agent-tasks/" + task + "/consent", "POST", body)
        }
    }
}

/// The review's posts and the ones answered since the last read. An answered card offers nothing until a read that
/// started after its answer comes back, so a second answer can't go out from a card Core has already moved on from.
public struct ReachCards {
    public private(set) var posts: [Record]?
    public private(set) var answered: Set<String> = []
    private var reads = 0
    public init() {}

    /// Starts a read: pass the number to `apply`.
    public mutating func begin() -> Int { reads += 1; return reads }
    /// An answer went out, or may have: its card waits for a fresh read, and reads already in flight no longer apply.
    public mutating func sent(_ id: String) { answered.insert(id); reads += 1 }
    /// Core refused the answer (4xx): it moved nothing, so the card offers its answers again.
    public mutating func refused(_ id: String) { answered.remove(id) }
    /// Whether `read` is still the newest read: an older one that fails says nothing about the list on screen.
    public func current(_ read: Int) -> Bool { read == reads }
    /// A read's posts, kept only when no read or answer started after it.
    public mutating func apply(_ next: [Record], read: Int) -> Bool {
        guard read == reads else { return false }
        (posts, answered) = (next, [])
        return true
    }
    public func offered(_ post: Record) -> [ReachAnswer] { answered.contains(post.id) ? [] : ReachAnswer.offered(post) }
}

public extension CoreAPI {
    /// A task's posts, each read whole: the ones in `keep` (the tapped post and any already shown, so an answered card
    /// stays on screen with its new state) plus every Needs you item of this task that has a post id.
    /// A post that is gone (404) is left out.
    func reachPosts(task: String, keep: [String]) async throws -> [Record] {
        guard UUID(uuidString: task) != nil else { throw CoreError("This task is not available.") }
        var ids: [String] = []
        for id in try await keep + call("/api/attention").records("items").filter({ $0.text("taskId") == task }).map({ $0.text("postId") })
            where !id.isEmpty && !ids.contains(id) { ids.append(id) }
        var posts: [Record] = []
        for id in ids where UUID(uuidString: id) != nil {
            do {
                let post = try await call("/api/reach/posts/" + id).object("post")
                if post.text("taskId") == task { posts.append(post) }
            } catch let error as CoreError where error.status == 404 { continue }
        }
        return posts
    }
}

/// A post's exact text as its card shows it. Hidden characters are escaped as `\u{200b}`: C0 controls (except newline and
/// tab), DEL, C1 controls, and invisible or format characters. One U+FE0F right after a visible character is kept, since it
/// is an emoji's presentation. A run of more than two blank lines becomes one "⋯ 40 blank lines ⋯" line.
/// Core refuses these characters, so a card should never see one; if it does, nothing stays hidden.
public enum ReachText {
    public static func shown(_ text: String) -> String {
        var out = "", visible = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let control = (v < 0x20 && v != 0x0a && v != 0x09) || (0x7f...0x9f).contains(v)
            let hidden = scalar.properties.generalCategory == .format || scalar.properties.isDefaultIgnorableCodePoint
            if control || hidden && !(v == 0xfe0f && visible) { out += "\\u{" + String(v, radix: 16) + "}" } else { out.unicodeScalars.append(scalar) }
            visible = !hidden && !control
        }
        var lines: [String] = [], blank = 0
        func flush() {
            lines += blank > 2 ? ["⋯ \(blank) blank lines ⋯"] : Array(repeating: "", count: blank)
            blank = 0
        }
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { blank += 1 } else { flush(); lines.append(String(line)) }
        }
        flush()
        return lines.joined(separator: "\n")
    }
}
