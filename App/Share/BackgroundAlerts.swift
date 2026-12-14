// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UserNotifications
import AdastrionClient
#if os(iOS)
import BackgroundTasks
#endif

/// Opt-in alerts without push: iOS background refresh, when iOS chooses, or on the Mac a check each
/// minute while the app runs. Reads the chat list and Inbox the app shows; posts local notifications.
@MainActor enum BackgroundAlerts {
    static let task = "com.adastrion.code.alerts"
    private static let key = "background-alerts"
    /// The open workspace. A background launch signs in from the Keychain instead.
    static weak var workspace: Workspace?
    /// The check running now: the next one waits for it, so two never overwrite each other's record.
    private static var last: Task<Void,Never>?

    private static var ledger: AlertLedger? {
        get { UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(AlertLedger.self,from:$0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data,forKey:key) }
            else { UserDefaults.standard.removeObject(forKey:key) }
        }
    }
    static var enabled: Bool { ledger != nil }

    /// Asks for permission, then records what is there now so only later changes alert.
    static func enable() async -> String? {
        guard let owner = Handoff.owner else { return nil }
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) ?? false
        // Signed out while iOS asked: nothing to turn on.
        guard Handoff.owner == owner else { return nil }
        guard allowed else { return "Allow notifications for Adastrion Code in Settings, then try again." }
        ledger = AlertLedger(owner:owner)
        schedule()
        await check(post:false)
        return nil
    }

    /// Alerts build 7 left on for `owner` (`saved`: its saved sign-in), read before anything resets them.
    static func build7(for owner: SignIn, saved: String?) -> AlertLedger? {
        AlertLedger.upgrade(UserDefaults.standard.data(forKey:key),saved:saved,to:owner)
    }

    /// On again after the upgrade, from a fresh baseline: this first check records what is there without alerting.
    static func resume(_ record: AlertLedger) {
        ledger = record
        schedule()
        Task { await check(post:false) }
    }

    /// Off or signed out: no record, no scheduled check and no delivered alert stays.
    static func reset() {
        ledger = nil
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:task)
        #endif
    }

    static func schedule() {
        #if os(iOS)
        guard enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier:task)
        request.earliestBeginDate = Date(timeIntervalSinceNow:15 * 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    /// iOS background refresh: book the next one, then check.
    static func refresh() async {
        schedule()
        await check(post:true)
    }

    static func check(post: Bool) async { await serially { await run(post:post) } }

    /// The app leaves the screen: what `owner`'s chat list showed counts as seen. It only adds, so a list that
    /// hadn't loaded yet forgets nothing. A request here could take in a reply that arrived after the owner looked,
    /// and that reply would then never alert.
    static func baseline(_ chats: [Record], from owner: SignIn) async {
        await serially {
            guard var record = ledger, record.owner == owner, Handoff.owner == owner else { return }
            record.saw(chats:chats)
            ledger = record
        }
    }

    private static func serially(_ work: @escaping @MainActor () async -> Void) async {
        let previous = last
        let next = Task { await previous?.value; await work() }
        last = next
        await next.value
    }

    private static func run(post: Bool) async {
        guard let record = ledger else { return }
        let owner = record.owner
        // Still the sign-in this record belongs to, after every await.
        let current = { ledger == record && (Handoff.owner ?? owner) == owner }
        let api: CoreAPI
        var token: String?
        if let workspace, Handoff.owner == owner { api = workspace.api }
        else if Handoff.owner == nil, let saved = try? Vault.read(),
                SignIn(origin:saved.origin,account:owner.account,client:saved.client) == owner,
                let cold = try? CoreAPI(origin:Origin(saved.origin),cookie:saved.token) { api = cold; token = saved.token }
        else { return }
        /// Nil when it fails, except for a 401, which ends the session.
        func read(_ path: String, _ query: [String:String], _ key: String) async throws -> [Record]? {
            do { return try await api.call(path,query:query).records(key) }
            catch let error as CoreError where error.status == 401 { throw error }
            catch { return nil }
        }
        // ponytail: the device clock dates the list against the server's question times; a skew of a few seconds
        // can alert a question twice, or once for two asked right at the read.
        let started = Date()
        let chats: [Record]?, agents: [Record]?
        var inbox: [Record]?
        do {
            chats = try await read("/api/chats",["include":"device"],"chats")
            agents = try await read("/api/agents",[:],"agents")
            // Without the coworker list the mutes are unknown, so the Inbox waits for the next check.
            if agents != nil { inbox = try await read("/api/attention",["include":"device,rooms,memories,check_ins,watches,routines,actions"],"items") }
        } catch {
            if current() { expire(error,token:token) }
            return
        }
        guard let chats, current() else { return }
        let silenced = agents.map { Set($0.filter { $0.flag("muted") || $0.text("state") == "archived" }.map(\.id)) }
        var next = record
        let alerts = next.review(chats:chats,inbox:inbox,silenced:silenced,at:started)
        ledger = next
        guard post else { return }
        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            var info = ["owner":owner.key]
            if let chat = alert.chat { info["chat"] = chat }
            content.userInfo = info
            guard ledger == next, (Handoff.owner ?? owner) == owner else { return }
            try? await center.add(UNNotificationRequest(identifier:alert.id,content:content,trigger:nil))
            // Signed out while it was being added: take it back.
            guard ledger == next, (Handoff.owner ?? owner) == owner else {
                center.removePendingNotificationRequests(withIdentifiers:[alert.id])
                center.removeDeliveredNotifications(withIdentifiers:[alert.id])
                return
            }
        }
    }

    /// A confirmed 401 for this record's sign-in: the same cleanup as signing out.
    private static func expire(_ error: Error, token: String?) {
        if let workspace { workspace.report(error); return }
        guard let token, (try? Vault.read())?.token == token else { return }
        Vault.clear()
        Handoff.signOut(expired:true)
    }
}

struct BackgroundAlertToggle: View {
    let workspace: Workspace
    @State private var on = BackgroundAlerts.enabled
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Toggle("Alerts in the background",isOn:Binding(get:{on},set:{ value in
            busy = true
            Task {
                defer { busy = false }
                if value { problem = await BackgroundAlerts.enable() }
                else { BackgroundAlerts.reset(); problem = nil }
                on = BackgroundAlerts.enabled
            }
        })).disabled(busy).accessibilityIdentifier("background-alerts")
        Group {
            #if os(iOS)
            Text("Without push, iOS decides when Adastrion Code may check: often hours apart, later on low battery, never in Low Power Mode, after you swipe the app away or with Background App Refresh off. Each check shows a notification once for a finished reply, a question or a new Inbox item.")
            #else
            Text("While Adastrion Code runs in the background, it checks every minute and shows a notification once for a finished reply, a question or a new Inbox item.")
            #endif
        }.font(.footnote).foregroundStyle(.secondary)
        if let problem { Text(problem).foregroundStyle(.red) }
    }
}
