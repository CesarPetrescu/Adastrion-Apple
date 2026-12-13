// SPDX-License-Identifier: GPL-3.0-only
import Network

/// Wi-Fi, cellular and offline changes, as (usable, interface types in use), for `Link.update`.
func pathUpdates() -> AsyncStream<(Bool, [String])> {
    AsyncStream { continuation in
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let kinds: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet, .other]
            continuation.yield((path.status == .satisfied, kinds.filter(path.usesInterfaceType).map { "\($0)" }))
        }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "network-path"))
    }
}
