#if os(macOS)
import Foundation

struct FilterSubject: Codable, Hashable {
    let pid: Int
    let token: String

    func matches(uid: uid_t) -> Bool {
        guard uid != 0, (2...Int(Int32.max)).contains(pid) else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(Int32(pid), PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == uid, info.pbi_ruid == uid else { return false }
        return token == "darwin:\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
    }
}

enum ProcessRule: String, Codable {
    case pause, block, allow
}

struct FilterCommand: Codable {
    let subject: FilterSubject
    let rule: ProcessRule
    var scope = DestinationScope()
}

struct DestinationScope: Codable, Equatable {
    var network: String?
    var port: Int?

    var valid: Bool {
        if let network {
            guard network.utf8.count <= 64, let cidr = ProxyCIDR(network), cidr.prefixLength > 0 else { return false }
        }
        return port.map { (1...65535).contains($0) } ?? true
    }

    func includes(address: String?, remotePort: Int?) -> Bool {
        if let port, port != remotePort { return false }
        guard let network else { return true }
        guard let host = address?.split(separator: "%", maxSplits: 1).first else { return false }
        return ProxyCIDR(network)?.contains(String(host)) == true
    }
}

struct FilterReceipt: Codable, Identifiable {
    let subject: FilterSubject
    let rule: ProcessRule
    let scope: DestinationScope
    let secondsLeft: Int
    let held: Int
    let dropped: Int
    let overflowAllowed: Int
    var id: Int { subject.pid }
}

/// A single authenticated user session owns this gate. Only OS-provided new
/// flows enter it. Clock arguments are monotonic seconds, independent of wall time.
struct ProcessNetworkPolicy<Flow> {
    private struct Entry {
        let subject: FilterSubject
        let rule: ProcessRule
        let scope: DestinationScope
        let expires: TimeInterval
        var held: [Flow] = []
        var dropped = 0
        var overflow = 0
    }

    private var entries: [Int: Entry] = [:]
    private var heldCount = 0

    mutating func apply(_ command: FilterCommand, now: TimeInterval, matches: (FilterSubject) -> Bool,
                        release: (Flow, ProcessRule) -> Void) -> Bool {
        let subject = command.subject
        let previous = entries[subject.pid]
        guard previous == nil || previous?.subject == subject else { return false }
        if command.rule == .allow {
            guard previous != nil else { return false }
            finish(subject.pid, with: .allow, release: release)
            return true
        }
        guard command.scope.valid, previous == nil || previous?.scope == command.scope,
              previous != nil || entries.count < 64, matches(subject) else { return false }
        if previous?.rule == command.rule { return true }
        let count = previous?.held.count ?? 0
        finish(subject.pid, with: command.rule, release: release)
        entries[subject.pid] = Entry(subject: subject, rule: command.rule, scope: command.scope,
                                     expires: now + (command.rule == .pause ? 30 : 300), dropped: count)
        return true
    }

    mutating func decide(_ flow: Flow, pid: Int, address: String? = nil, remotePort: Int? = nil,
                         now: TimeInterval, matches: (FilterSubject) -> Bool) -> ProcessRule {
        guard let entry = entries[pid], now < entry.expires, matches(entry.subject),
              entry.scope.includes(address: address, remotePort: remotePort) else { return .allow }
        switch entry.rule {
        case .block:
            entries[pid]?.dropped += 1
            return .block
        case .pause:
            guard heldCount < 64 else {
                entries[pid]?.overflow += 1
                return .allow
            }
            entries[pid]?.held.append(flow)
            heldCount += 1
            return .pause
        case .allow: return .allow
        }
    }

    mutating func expire(now: TimeInterval, matches: (FilterSubject) -> Bool, release: (Flow, ProcessRule) -> Void) {
        for (pid, entry) in entries where now >= entry.expires || !matches(entry.subject) {
            finish(pid, with: .allow, release: release)
        }
    }

    mutating func reset(release: (Flow, ProcessRule) -> Void) {
        for pid in entries.keys { finish(pid, with: .allow, release: release) }
    }

    private mutating func finish(_ pid: Int, with verdict: ProcessRule, release: (Flow, ProcessRule) -> Void) {
        guard let previous = entries.removeValue(forKey: pid) else { return }
        heldCount -= previous.held.count
        for flow in previous.held { release(flow, verdict) }
    }

    func receipts(now: TimeInterval) -> [FilterReceipt] {
        entries.values.map { entry in
            FilterReceipt(subject: entry.subject, rule: entry.rule, scope: entry.scope,
                          secondsLeft: max(0, Int(ceil(entry.expires - now))),
                          held: entry.held.count, dropped: entry.dropped, overflowAllowed: entry.overflow)
        }.sorted { $0.id < $1.id }
    }
}
#endif
