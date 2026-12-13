// SPDX-License-Identifier: GPL-3.0-only
// The host without the Mac app: sign in, register folders and run, from a terminal (Linux and macOS).
import AdastrionHost
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let usage = """
Usage: adastrion-host login <https://server> | status | logout
       adastrion-host folder add <path> | grant <id> app|atlas on|off | forget <id> | list
       adastrion-host run
State: ADASTRION_HOST_HOME (default \(HostPaths.home.path)).
"""

func ask(_ prompt: String) -> String {
    print(prompt, terminator: "")
    fflush(stdout)
    return readLine()?.trimmingCharacters(in: .whitespaces) ?? ""
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// A folder as it counts on this computer (an Off or Forget made here applied), as the app shows it.
func show(_ s: HostState) {
    for f in s.counting {
        let forgetting = s.denied?[f.id]?.forget != nil ? " · not forgotten yet (Adastrion has not removed it)" : ""
        print("\(f.id)  \(f.path)  app control \(f.appControl ? "on" : "off") · Atlas \(f.atlasDelegation ? "on" : "off")\(forgetting)")
    }
}

func link() throws -> CoreLink {
    guard let state = HostPaths.load(), state.signedIn else { fail("Not signed in. Run: adastrion-host login <server>") }
    return try CoreLink(state: state)
}

let args = Array(CommandLine.arguments.dropFirst())
do {
    switch (args.first, args.dropFirst().first) {
    case ("login", let server?):
        try await CoreLink.dropPending()
        let link = try CoreLink(state: HostState(server: server))
        let grant = try await link.authorize(version: AdastrionHostInfo.version)
        print("To sign in, open \(grant.verificationURIComplete.isEmpty ? grant.verificationURI : grant.verificationURIComplete)")
        print("and check the code \(grant.userCode).")
        let account = try await link.redeem(grant)
        print("Approved by \(account.email) (\(account.name)).")
        print(AdastrionHostInfo.disclosure.map { "• " + $0 }.joined(separator: "\n"))
        guard ask("Type yes to accept remote work on this computer for \(account.email): ") == "yes" else {
            await link.signOut()
            fail("Not accepted. This computer was signed out.")
        }
        let name = ask("Name this device [\(await link.state.deviceName)]: ")
        try await link.confirm(name: name)
        print("Signed in as \(await link.state.deviceName).")
    case ("status", _):
        guard let s = HostPaths.load() else { print("Not signed in."); break }
        print("\(s.server) · \(s.deviceName) · \(s.account.email)\(s.confirmedAt == nil ? " · not confirmed" : "")")
        show(s)
    case ("logout", _):
        // the sign-in is forgotten only by the process that holds the host folder
        do { try HostPaths.lock() } catch let e as HostError where e.code == "host_busy" {
            fail("The Mac app or adastrion-host run is using this sign-in. Sign out in the app (or stop run), then try again.")
        }
        let r = try await link().signOut()
        if let e = r.local { fail("Not signed out: this computer could not forget its sign-in (\(e.localizedDescription)).") }
        print(r.revoked ? "Signed out." : "Signed out on this computer. Adastrion could not be reached: remove this device there to end its sign-in.")
    case ("folder", "list"):
        show(try await link().state)
    case ("folder", "add"):
        guard args.count == 3 else { fail(usage) }
        let host = try await CodeHost(link: try link(), version: AdastrionHostInfo.version)
        let f = try await host.addFolder(URL(fileURLWithPath: args[2]))
        print("Registered \(f.path) as \(f.id). App control \(f.appControl ? "on" : "off") · Atlas \(f.atlasDelegation ? "on" : "off").")
    case ("folder", "grant"):
        guard args.count == 5, ["app", "atlas"].contains(args[3]), ["on", "off"].contains(args[4]) else { fail(usage) }
        let link = try link()
        let on = args[4] == "on"
        guard let folder = await link.state.folders.first(where: { $0.id == args[2] }) else { fail("No such folder.") }
        if on {
            let what = args[3] == "app" ? AdastrionHostInfo.appControlConsent : AdastrionHostInfo.atlasConsent
            let state = await link.state
            guard ask("\(what)\nFolder: \(folder.path)\nAccount: \(state.account.email) on \(state.server)\nType yes to turn it on: ") == "yes" else { fail("Unchanged.") }
        }
        let host = try await CodeHost(link: link, version: AdastrionHostInfo.version)
        try await host.setGrants(folder.id, appControl: args[3] == "app" ? on : nil, atlasDelegation: args[3] == "atlas" ? on : nil)
        // what counts on this computer now, not what was asked for
        guard let now = host.status.folders.first(where: { $0.id == folder.id })?.folder else { fail("No such folder.") }
        print("\(now.path): app control \(now.appControl ? "on" : "off") · Atlas \(now.atlasDelegation ? "on" : "off").")
    case ("folder", "forget"):
        guard args.count == 3 else { fail(usage) }
        let host = try await CodeHost(link: try link(), version: AdastrionHostInfo.version)
        try await host.forget(args[2])
        print("Forgotten.")
    case ("run", _):
        let link = try link()
        guard await link.state.confirmedAt != nil else { fail("This sign-in was not accepted on this computer. Run login again.") }
        let host = try await CodeHost(link: link, version: AdastrionHostInfo.version)
        var last = ""
        host.onChange = { s in
            let line = "\(s.connection) · \(s.sessions.count) session(s), \(s.sessions.filter(\.running).count) running\(s.lastError.map { " · \($0)" } ?? "")"
            if line != last { last = line; print(line); fflush(stdout) }
        }
        host.start()
        signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
        let stop = { (s: Int32) -> DispatchSourceSignal in
            let src = DispatchSource.makeSignalSource(signal: s)
            // Pi and its tree end before the command does
            src.setEventHandler {
                Task {
                    if !(await host.shutdown()) { FileHandle.standardError.write(Data("Some of Pi's processes may still be running.\n".utf8)) }
                    exit(0)
                }
            }
            src.resume()
            return src
        }
        let signals = [stop(SIGINT), stop(SIGTERM)]
        _ = signals
        while true { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
    default:
        print(usage)
    }
} catch {
    fail(error.localizedDescription)
}
