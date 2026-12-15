// SPDX-License-Identifier: GPL-3.0-only
#if os(iOS)
import SwiftUI
import UserNotifications
import AdastrionClient

final class PushDelegate: NSObject, UIApplicationDelegate {
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token:Data) {
        ApplePush.shared.received(token)
    }
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error) {
        ApplePush.shared.failed("Apple push needs a signed push-enabled build. You can still use Home Screen notifications.")
    }
}

@Observable @MainActor final class ApplePush {
    static let shared = ApplePush()
    private let key = "apple-push-subscription"
    private(set) var busy = false
    private(set) var message = ""
    private(set) var enabled = false
    private weak var workspace:Workspace?
    private var owner:SignIn?
    private var registration:PushSubscription?
    private var pending:PushSubscription?
    private var version = 0

    func bind(_ w:Workspace,_ user:SignIn) {
        guard owner != user || workspace !== w else { return }
        owner = user; workspace = w
        guard let map = UserDefaults.standard.dictionary(forKey:key) as? [String:String],map["owner"] == user.key,
              let id = map["id"], let stored = try? PushSubscription(id) else { return }
        enabled = true; registration = stored; pending = stored
        UIApplication.shared.registerForRemoteNotifications()
    }
    func enable() async {
        guard let workspace, !busy, Handoff.owner == owner else { return }
        busy = true; message = ""
        let original = version
        do {
            guard try await workspace.api.call("/api/push/apple").flag("enabled") else {
                throw CoreError("Apple push is unavailable on this server.")
            }
            guard try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) else {
                throw CoreError("Allow notifications in Settings first.")
            }
            guard original == version else { return }
            pending = try PushSubscription(UUID().uuidString)
            UIApplication.shared.registerForRemoteNotifications()
        } catch { if version == original { failed("Use Home Screen alerts if this server or build has no Apple push. " + error.localizedDescription) } }
    }
    func received(_ token:Data) {
        guard let sub = pending ?? registration, let owner, owner == Handoff.owner, let workspace else { return }
        let original = version
        busy = true
        Task {
            do {
                let result = try await sub.enable(token:token).send(using:workspace.api)
                guard original == version, self.owner == owner else {
                    _ = try? await sub.disable.send(using:workspace.api); return
                }
                guard result.flag("registered") else { throw CoreError("Apple push is unavailable on this server.") }
                UserDefaults.standard.set(["owner":owner.key,"id":sub.installation],forKey:key)
                enabled = true; busy = false; registration = sub; pending = nil; message = ""
                BackgroundAlerts.reset()
            } catch { if version == original { failed(error.localizedDescription) } }
        }
    }
    func failed(_ text:String) { message = text; busy = false; pending = nil }
    func disable() async {
        guard let workspace, let registration, !busy else { return }
        busy = true
        let original = version
        do {
            _ = try await registration.disable.send(using:workspace.api)
            if original == version { clear() }
        } catch { if original == version { failed(error.localizedDescription) } }
    }
    func clear() {
        version += 1
        if enabled || pending != nil { UIApplication.shared.unregisterForRemoteNotifications() }
        UserDefaults.standard.removeObject(forKey:key)
        pending = nil; registration = nil; busy = false; message = ""; enabled = false
    }
    func route(_ fields:[AnyHashable:Any]) -> Handoff.Route? {
        guard let map = UserDefaults.standard.dictionary(forKey:key) as? [String:String],
              let owner = map["owner"], let id = map["id"], let sub = try? PushSubscription(id),
              let target = sub.target(fields) else { return nil }
        return Handoff.Route(target:target,owner:owner)
    }
}

struct PushSettings:View {
    let workspace:Workspace
    private let push = ApplePush.shared
    var body: some View {
        #if ADASTRION_SIGNED_PUSH
        Toggle("Immediate Apple alerts",isOn:Binding(get:{push.enabled},set:{ value in
            Task { if value { await push.enable() } else { await push.disable() } }
        })).disabled(push.busy)
        if !push.message.isEmpty { Text(push.message).font(.footnote) }
        #endif
        if !push.enabled { BackgroundAlertToggle(workspace:workspace) }
        DisclosureGroup("Home Screen push alerts") {
            Text("Open the site in Safari. Choose Share, then Add to Home Screen. Open the saved app, sign in and turn on Settings → Notifications. Alerts open the web app.").font(.footnote)
            Link("Open notification settings",destination:workspace.api.origin.url.appendingPathComponent("settings").appending(queryItems:[URLQueryItem(name:"tab",value:"notifications")]))
        }
    }
}
#endif
