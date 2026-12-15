// SPDX-License-Identifier: GPL-3.0-only
#if os(macOS) || os(Linux)
import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// Runs on the host's queue. Refuse before journaling, so Core can retry the same prompt when the slot clears.
struct AgentSlots {
    struct Agent {
        let chat, tree, workspace, cwd: String
        init(_ chat: String, _ tree: String, _ workspace: String, _ cwd: String) {
            self.chat = chat; self.tree = tree; self.workspace = workspace; self.cwd = cwd
        }
        init(_ s: Session) { self.init(s.chatId,s.tree,s.meta.workspaceId,s.meta.cwd) }
    }
    struct Settings: Codable {
        let revision: Int
        let agentsAtOnce: Int?
        let folders: [String:Int]
        init(_ p: Frame) throws {
            let error = HostError("bad_request", "Expected computer and folder limits between 1 and 50.")
            guard let n = p["revision"] as? Int, (0...2147483648).contains(n), Session.boolean(p["revision"]) == nil,
                  let list = p["folders"] as? [Frame], list.count <= 500 else { throw error }
            revision = n
            agentsAtOnce = p["agentsAtOnce"] as? Int
            guard p["agentsAtOnce"] is NSNull || ((1...50).contains(agentsAtOnce ?? 0) && Session.boolean(p["agentsAtOnce"]) == nil)
                else { throw error }
            var limits: [String:Int] = [:]
            for f in list {
                guard let id = f["workspaceId"] as? String, Wire.validId(id), let n = f["agents"] as? Int,
                      Session.boolean(f["agents"]) == nil, (1...50).contains(n) else { throw error }
                limits[id] = n
            }
            folders = limits
        }
    }
    struct Wait {
        let agent: Agent, since: Date
        var last: Date, kind: String, ahead: Int, limit: Int
        var frame: Frame { ["kind":kind,"ahead":ahead,"limit":limit,"since":ISO8601DateFormatter().string(from:since)] }
    }
    static let automatic = max(1,min(50,ProcessInfo.processInfo.activeProcessorCount,Int(ProcessInfo.processInfo.physicalMemory >> 30) - 2))
    var settings: Settings?
    var negotiated = false
    var limit: Int { settings?.agentsAtOnce ?? Self.automatic }
    var waiting: [Wait] = []
    var holds: [String:(agent:Agent, expiry:Date)] = [:]

    mutating func expire(_ now: Date) {
        holds = holds.filter { $0.value.expiry > now }
        waiting.removeAll { now.timeIntervalSince($0.last) > 45 }
    }

    mutating func claim(_ a: Agent, active: [Agent], paths: [String:String], now: Date = Date()) -> Wait? {
        expire(now)
        let previous = waiting.first { $0.agent.chat == a.chat }
        let older = waiting.prefix { $0.agent.chat != a.chat }.filter { now.timeIntervalSince($0.last) < 10 }
        waiting.removeAll { $0.agent.chat == a.chat }
        if active.contains(where: { $0.chat == a.chat }) { return nil }
        let shared = paths.filter { negotiated && (settings?.folders[$0.key] ?? 1) > 1 && Folders.within(a.cwd,$0.value) }
            .min { $0.value.count < $1.value.count }
        let root = shared?.value ?? a.cwd
        let capacity = shared.flatMap { settings?.folders[$0.key] } ?? 1
        func overlaps(_ item: Agent) -> Bool { Folders.within(item.cwd, root) || Folders.within(root, item.cwd) }
        let trees = Set((active + holds.values.map(\.agent)).filter(overlaps).map(\.tree))
        let folderLine = Set(older.filter { $0.kind == "folder" && overlaps($0.agent) }.map { $0.agent.tree }).subtracting(trees)
        let computerLine = older.filter { $0.kind == "computer" }.count
        let folderFull = !trees.contains(a.tree) && trees.count + folderLine.count >= capacity
        if !folderFull && (!negotiated || active.count + computerLine < limit) { return nil }
        let w = Wait(agent:a,since:previous?.since ?? now,last:now,kind:folderFull ? "folder" : "computer",
                     ahead:folderFull ? folderLine.count : computerLine,limit:folderFull ? capacity : limit)
        waiting.append(w)
        waiting.sort { $0.since < $1.since }
        return w
    }

    static var freeMemory: UInt64 {
        #if os(macOS)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(stats.free_count) * UInt64(vm_kernel_page_size) : 0
        #else
        return UInt64(max(0,sysconf(Int32(_SC_AVPHYS_PAGES)))) * UInt64(max(0,sysconf(Int32(_SC_PAGESIZE))))
        #endif
    }
}

extension CodeHost {
    var activeAgents: [AgentSlots.Agent] { sessions.values.filter(\.busy).map(AgentSlots.Agent.init) }
    func claim(_ session: Session, command: String) -> Bool {
        let paths = Dictionary(folders.map { ($0.id,$0.path) }, uniquingKeysWith: { first,_ in first })
        let active = activeAgents
        guard let w = slots.claim(.init(session),active:active,paths:paths) else { return true }
        let folder = w.kind == "folder"
        var f: Frame = ["type":"error","code":folder ? "workspace_busy" : "computer_busy","ref":command,
                        "message":folder ? "Waiting for a folder slot." : "Waiting for a free agent on this computer."]
        if slots.negotiated { f["queue"] = w.frame }
        if folder && slots.holds.values.contains(where: { $0.agent.workspace == session.meta.workspaceId }) { f["reason"] = "ultra" }
        channel.send(f)
        reportAgents()
        return false
    }

    func parallelRequest(_ method: String, _ p: Frame) throws -> Frame {
        switch method {
        case "device/settings":
            let next = try AgentSlots.Settings(p)
            try HostPaths.write(JSONEncoder().encode(next),to:limitsFile)
            slots.settings = next
            reportAgents()
            return ["revision":next.revision,"limit":slots.limit,"auto":AgentSlots.automatic]
        case "agents/stop-all":
            let skip = Set((p["skip"] as? [String] ?? []).prefix(10000))
            slots.waiting.removeAll { !skip.contains($0.agent.chat) }
            let work = sessions.values.filter { $0.busy && !skip.contains($0.chatId) }
            for s in work { s.stop([:]) }
            return ["stopped":work.map(\.chatId)]
        default:
            guard let id = p["workspaceId"] as? String, let tree = p["treeId"] as? String, Wire.validId(tree) else {
                throw HostError("bad_request","Name a folder and lead chat.")
            }
            let key = id + "/" + tree
            if method == "folder/release" { return ["released":slots.holds.removeValue(forKey:key) != nil] }
            if let error = allowed(id) { throw error }
            guard let f = folder(id), let ttl = p["ttlMs"] as? Int, (1000...600000).contains(ttl),
                  let lead = sessions[tree], lead.meta.workspaceId == id, lead.meta.helper == nil, lead.meta.mode == "direct" else {
                throw HostError("bad_request","A folder hold needs a local lead and a duration of 1–600 seconds.")
            }
            slots.holds[key] = (.init(tree,tree,id,f.path),Date().addingTimeInterval(Double(ttl) / 1000))
            return ["held":true,"ttlMs":ttl]
        }
    }

    func reportAgents() {
        guard slots.negotiated, channel.state == .online, !reportScheduled else { return }
        reportScheduled = true
        queue.asyncAfter(deadline:.now() + 0.2) { [weak self] in
            guard let self else { return }
            reportScheduled = false
            guard slots.negotiated && channel.state == .online else { return }
            slots.expire(Date())
            let active = activeAgents
            let rows: [Frame] = sessions.values.compactMap { s -> Frame? in
                let wait = self.slots.waiting.first { $0.agent.chat == s.chatId }
                guard s.ready || s.busy || wait != nil else { return nil }
                var item: Frame = ["chatId":s.chatId,"engine":s.ready ? "up" : "down",
                                   "state":s.busy ? "running" : wait == nil ? "idle" : "waiting"]
                item["queue"] = wait?.frame
                return item
            }
            let groups: [Frame] = folders.prefix(500).compactMap { f in
                let holders = active.filter { $0.workspace == f.id }.map(\.chat)
                let waiting = self.slots.waiting.filter { $0.agent.workspace == f.id }.count
                guard !holders.isEmpty || waiting > 0 else { return nil }
                return ["workspaceId":f.id,"holders":holders,"waiting":waiting,"limit":self.slots.settings?.folders[f.id] ?? 1]
            }
            let status: Frame = ["at":ISO8601DateFormatter().string(from:Date()),
                "agents":["auto":AgentSlots.automatic,"limit":slots.limit,"running":active.count,"waiting":slots.waiting.count],
                "cpu":["count":ProcessInfo.processInfo.activeProcessorCount],
                "memory":["total":ProcessInfo.processInfo.physicalMemory,"free":AgentSlots.freeMemory],
                "sessions":Array(rows.prefix(256)),"folders":groups]
            channel.send(["type":"device.status","status":status], windowed:false)
        }
    }
}
#endif
