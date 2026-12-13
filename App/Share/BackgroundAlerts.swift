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
    /// The open session. A background relaunch signs in from the Keychain instead.
    static var session: CoreAPI?

    private static var ledger: AlertLedger? {
        get { UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(AlertLedger.self,from:$0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data,forKey:key) }
            else { UserDefaults.standard.removeObject(forKey:key) }
        }
    }
    static var enabled: Bool { ledger != nil }

    /// Asks for permission, then records what is there now so only later changes alert.
    static func enable(user: String) async -> String? {
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) ?? false
        guard allowed else { return "Allow notifications for Adastrion Code in Settings, then try again." }
        ledger = AlertLedger(user:user)
        schedule()
        await check(post:false)
        return nil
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

    static func check(post: Bool) async {
        guard var record = ledger,
              let api = session ?? (try? Vault.read()).flatMap({ try? CoreAPI(origin:Origin($0.origin),cookie:$0.token) }),
              let chats = try? await api.call("/api/chats").records("chats") else { return }
        let inbox = try? await api.call("/api/attention",query:["include":"device,rooms,memories,check_ins,watches,routines,actions"]).records("items")
        guard ledger?.user == record.user else { return }
        let alerts = record.review(chats:chats,inbox:inbox)
        ledger = record
        guard post else { return }
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            if let chat = alert.chat { content.userInfo = ["chat":chat] }
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:alert.id,content:content,trigger:nil))
        }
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
                if value { problem = await BackgroundAlerts.enable(user:workspace.account.id) }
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
