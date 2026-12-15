// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS)
import SwiftUI
@preconcurrency import Sparkle

/// Only distributions that embed an HTTPS feed and an Ed25519 public key start Sparkle.
@MainActor @Observable
final class MacUpdates: NSObject, SPUUpdaterDelegate {
    static let shared = MacUpdates()
    private var controller: SPUStandardUpdaterController?
    private(set) var phase = "manual"
    private(set) var release: String?
    var configured: Bool { controller != nil }
    var automatic = false {
        didSet {
            controller?.updater.automaticallyChecksForUpdates = automatic
            report()
        }
    }

    func start() {
        guard controller == nil,
              let info = Bundle.main.infoDictionary, let value = info["SUFeedURL"] as? String,
              let url = URL(string:value), url.scheme == "https", url.host != nil,
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded:key)?.count == 32 else { return }
        let c = SPUStandardUpdaterController(startingUpdater:true,updaterDelegate:self,userDriverDelegate:nil)
        controller = c
        phase = "current"
        automatic = c.updater.automaticallyChecksForUpdates
    }
    func check() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        set("checking")
        controller.checkForUpdates(nil)
    }
    func report() { ThisMac.shared.updateStatus(phase,version:release,automatic:automatic) }
    private func set(_ state:String,_ item:SUAppcastItem? = nil) {
        phase = state
        release = item?.displayVersionString
        report()
    }
    func updater(_ updater:SPUUpdater,didFindValidUpdate item:SUAppcastItem) { set("available",item) }
    func updaterDidNotFindUpdate(_ updater:SPUUpdater) { set("current") }
    func updaterDidNotFindUpdate(_ updater:SPUUpdater,error:Error) { set("current") }
    func updater(_ updater:SPUUpdater,willDownloadUpdate item:SUAppcastItem,with request:NSMutableURLRequest) { set("downloading",item) }
    func updater(_ updater:SPUUpdater,didExtractUpdate item:SUAppcastItem) { set("staged",item) }
    func updater(_ updater:SPUUpdater,didAbortWithError error:Error) { set("failed") }
    func updater(_ updater:SPUUpdater,shouldPostponeRelaunchForUpdate item:SUAppcastItem,
                 untilInvokingBlock installHandler:@escaping () -> Void) -> Bool {
        guard !ThisMac.shared.canUpdate else { return false }
        set("staged",item)
        Task { @MainActor in
            while !ThisMac.shared.canUpdate {
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
            }
            installHandler()
        }
        return true
    }
    func updaterShouldRelaunchApplication(_ updater:SPUUpdater) -> Bool { ThisMac.shared.canUpdate }
    func updaterWillRelaunchApplication(_ updater:SPUUpdater) { set("updating") }
}

struct MacUpdateSection: View {
    private let mac = ThisMac.shared
    var body: some View {
        @Bindable var updates = MacUpdates.shared
        Section("Updates") {
            LabeledContent("Installed",value:Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Test build")
            if updates.configured {
                Toggle("Automatically check for updates", isOn:$updates.automatic)
                Button("Check for updates…") { updates.check() }.disabled(updates.phase == "checking")
                if mac.status.updateHold { Text("Installation paused by the server.") }
                else if updates.phase == "staged" && mac.status.busy { Text("Installation will wait for current work to finish.") }
                else if updates.phase == "failed" { Text("The last update check failed. Try again.") }
            } else {
                Link("View test builds on GitHub",destination:URL(string:"https://github.com/CesarPetrescu/Adastrion-Apple/actions/workflows/apple.yml")!)
                Text("This test build uses manual updates.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
#endif
