import Foundation

/// Only user-entered rules belong in a reusable profile.
public struct SitePolicy: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case block, allow }

    struct Rule: Codable, Identifiable, Equatable, Sendable {
        let host: String
        let subdomains: Bool
        var id: String { host }

        func covers(_ name: String) -> Bool {
            name == host || (subdomains && name.hasSuffix("." + host))
        }
    }

    var mode: Mode = .block
    var rules: [Rule] = []

    func blocks(matching rule: Rule?) -> Bool {
        mode == .block ? rule != nil : rule == nil
    }

    var valid: Bool {
        (1...SiteFirewall.limit).contains(rules.count) &&
        Set(rules.map(\.host)).count == rules.count &&
        rules.allSatisfy { SiteFirewall.hostname($0.host) == $0.host }
    }
}

public struct SiteFirewall: Codable, Equatable, Sendable {
    public enum Change: Codable, Sendable {
        case block(host: String, subdomains: Bool)
        case allow(host: String, subdomains: Bool)
        case remove(host: String)
        case replace(SitePolicy)
        case clear
        case permit(host: String, minutes: Int)
        case revoke(host: String)
        case recordDecisions(Bool)
    }

    struct Permit: Codable, Equatable, Identifiable, Sendable {
        let host: String
        let deadline: TimeInterval
        var id: String { host }
    }

    struct Decision: Codable, Equatable, Identifiable, Sendable {
        enum Outcome: String, Codable, Sendable, CaseIterable { case allowed, blocked, exception, skipped, refused }
        let id: UUID
        let date: Date
        let outcome: Outcome
        let rule: String?
    }

    static let limit = 64
    static let permitLimit = 16
    static let historyLimit = 64
    private(set) var policy = SitePolicy()
    private(set) var hits: [String: Int] = [:]
    private(set) var blocked = 0
    private(set) var unnamed = 0
    private(set) var permits: [Permit] = []
    private(set) var recording = false
    private(set) var history: [Decision] = []
    var rules: [SitePolicy.Rule] { policy.rules }
    var active: Bool { !rules.isEmpty }

    // Shared between the app and the provider. Sleep counts towards expiry.
    static var now: TimeInterval {
        #if os(macOS)
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return Double(mach_continuous_time()) * Double(scale.numer) / Double(scale.denom) / 1e9
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }

    static func hostname(_ input: String) -> String? {
        guard input.utf8.count <= 254, input.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let name = (input.hasSuffix(".") ? String(input.dropLast()) : input).lowercased()
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 253, labels.count > 1,
              labels.last?.first?.isLetter == true,
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                      && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else { return nil }
        return name
    }

    @discardableResult
    mutating func apply(_ change: Change, now: TimeInterval = Self.now) -> Bool {
        expirePermits(now: now)
        switch change {
        case .block(let input, let subdomains):
            return insert(input, subdomains: subdomains, mode: .block)
        case .allow(let input, let subdomains):
            return insert(input, subdomains: subdomains, mode: .allow)
        case .remove(let input):
            guard let host = Self.hostname(input), let i = rules.firstIndex(where: { $0.host == host }) else { return false }
            policy.rules.remove(at: i)
            hits.removeValue(forKey: host)
            if !active { self = Self() }
            else { removeRedundantPermits() }
        case .replace(let value):
            guard value.valid else { return false }
            self = Self()
            policy = value
            policy.rules.sort { $0.host.count > $1.host.count }
        case .clear:
            guard active else { return false }
            self = Self()
        case .permit(let input, let minutes):
            guard let name = Self.hostname(input), [5, 15, 60].contains(minutes),
                  decision(for: name, now: now).outcome == .blocked else { return false }
            guard permits.count < Self.permitLimit else { return false }
            permits.append(Permit(host: name, deadline: now + TimeInterval(minutes * 60)))
        case .revoke(let input):
            guard let name = Self.hostname(input), let i = permits.firstIndex(where: { $0.host == name }) else { return false }
            permits.remove(at: i)
        case .recordDecisions(let enabled):
            guard active else { return false }
            recording = enabled
            if !enabled { history.removeAll() }
        }
        return true
    }

    private mutating func insert(_ input: String, subdomains: Bool, mode: SitePolicy.Mode) -> Bool {
        guard !active || policy.mode == mode, let host = Self.hostname(input),
              rules.count < Self.limit, !rules.contains(where: { $0.host == host }) else { return false }
        policy.mode = mode
        policy.rules.append(.init(host: host, subdomains: subdomains))
        policy.rules.sort { $0.host.count > $1.host.count }
        removeRedundantPermits()
        return true
    }

    private mutating func removeRedundantPermits() {
        let list = policy
        permits.removeAll { permit in
            !list.blocks(matching: list.rules.first { $0.covers(permit.host) })
        }
    }

    mutating func expirePermits(now: TimeInterval = Self.now) {
        if !permits.isEmpty { permits.removeAll { $0.deadline <= now } }
    }

    func decision(for name: String, now: TimeInterval = Self.now) -> (outcome: Decision.Outcome, rule: String?) {
        if permits.contains(where: { $0.host == name && $0.deadline > now }) { return (.exception, name) }
        let rule = rules.first { $0.covers(name) }
        return (policy.blocks(matching: rule) ? .blocked : .allowed, rule?.host)
    }

    /// The socket filter skips unnamed flows. Guarded routes refuse them.
    mutating func blocks(_ hostname: String?, rejectUnnamed: Bool, now: TimeInterval = Self.now) -> Bool {
        guard active else { return false }
        expirePermits(now: now)
        guard let hostname, let name = Self.hostname(hostname) else {
            unnamed += 1
            record(rejectUnnamed ? .refused : .skipped, rule: nil)
            return rejectUnnamed
        }
        let (outcome, rule) = decision(for: name, now: now)
        if let rule, outcome != .exception { hits[rule, default: 0] += 1 }
        if outcome == .blocked { blocked += 1 }
        record(outcome, rule: rule)
        return outcome == .blocked
    }

    // Only the configured label crosses XPC. No previously unknown destination is retained.
    private mutating func record(_ outcome: Decision.Outcome, rule: String?) {
        guard recording else { return }
        if history.count == Self.historyLimit { history.removeFirst() }
        history.append(Decision(id: UUID(), date: Date(), outcome: outcome, rule: rule))
    }
}

#if os(macOS)
protocol SiteFilterController: AnyObject {
    var uid: uid_t { get }
    var closed: Bool { get set }
}

/// One authenticated connection owns the account list for its lifetime.
/// Reading an empty list doesn't reserve the filter for that user.
struct AccountSiteFirewall {
    private(set) var owner: (any SiteFilterController)?
    private(set) var sites = SiteFirewall()
    private(set) var processes: [FilterSubject: SiteFirewall] = [:]
    static let processLimit = 16

    private mutating func remove(_ key: FilterSubject) {
        processes.removeValue(forKey: key)
        if !sites.active && processes.isEmpty { owner = nil }
    }

    mutating func update(_ change: SiteFirewall.Change?, from peer: any SiteFilterController,
                         subject: FilterSubject? = nil,
                         matches: (FilterSubject, uid_t) -> Bool = { $0.matches(uid: $1) }) -> Bool? {
        guard !peer.closed, peer.uid != 0, owner == nil || owner === peer else { return nil }
        let accepted: Bool
        if let subject {
            guard subject.pid > 1, matches(subject, peer.uid) else {
                remove(subject)
                return false
            }
            if let previous = processes.keys.first(where: { $0.pid == subject.pid && $0 != subject }) {
                remove(previous)
            }
            guard let change else {
                processes[subject]?.expirePermits()
                return true
            }
            guard processes[subject] != nil || processes.count < Self.processLimit else { return false }
            var scoped = processes[subject] ?? SiteFirewall()
            accepted = scoped.apply(change)
            processes[subject] = scoped.active ? scoped : nil
        } else {
            guard let change else {
                sites.expirePermits()
                return true
            }
            accepted = sites.apply(change)
        }
        owner = sites.active || !processes.isEmpty ? peer : nil
        return accepted
    }

    mutating func expire(matches: (FilterSubject, uid_t) -> Bool = { $0.matches(uid: $1) }) {
        guard let owner else { return }
        sites.expirePermits()
        for key in processes.keys {
            if matches(key, owner.uid) { processes[key]?.expirePermits() }
            else { remove(key) }
        }
    }

    mutating func detach(_ peer: any SiteFilterController) {
        peer.closed = true
        if owner === peer { self = AccountSiteFirewall() }
    }

    mutating func blocks(uid: uid_t, hostname: String?, endpointName: String?, pid: Int? = nil,
                         matches: (FilterSubject, uid_t) -> Bool = { $0.matches(uid: $1) }) -> Bool {
        guard owner?.uid == uid else { return false }
        let name = hostname?.isEmpty == false ? hostname : endpointName
        if sites.blocks(name, rejectUnnamed: false) { return true }
        guard let pid, let key = processes.keys.first(where: { $0.pid == pid }) else { return false }
        guard matches(key, uid) else {
            remove(key)
            return false
        }
        return processes[key]?.blocks(name, rejectUnnamed: false) == true
    }
}
#endif
