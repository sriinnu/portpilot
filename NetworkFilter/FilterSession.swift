import Foundation
#if SWIFT_PACKAGE
@testable import PortManagerLib
#endif

/// One lifetime of a running provider. Old connections cannot join a later session.
/// The provider verifies the peer signature before handing over the connection.
final class FilterSession<Flow> {
    struct Destination {
        var address: String?
        var port: Int?
        var hostname: String?
        var endpointName: String?
    }

    private final class Controller: NSObject, FilterBridge, SiteFilterController {
        weak var session: FilterSession?
        let uid: uid_t
        var closed = false

        init(_ session: FilterSession, uid: uid_t) {
            self.session = session
            self.uid = uid
        }

        func update(_ command: Data?, reply: @escaping (Data?) -> Void) {
            reply(session?.receive(command, from: self))
        }

        func updateSites(_ command: Data?, reply: @escaping (Data?) -> Void) {
            reply(session?.receiveSites(command, from: self))
        }
    }

    private let lock = NSLock()
    private var active = true
    private var gate = ProcessNetworkPolicy<Flow>()
    private var controller: Controller?
    private var accountSites = AccountSiteFirewall()
    private let resume: (Flow, ProcessRule) -> Void

    init(resume: @escaping (Flow, ProcessRule) -> Void) {
        self.resume = resume
    }

    func attach(_ connection: NSXPCConnection) -> Bool {
        let uid = connection.effectiveUserIdentifier
        guard uid != 0, lock.withLock({ active }) else { return false }
        let peer = Controller(self, uid: uid)
        connection.exportedInterface = NSXPCInterface(with: FilterBridge.self)
        connection.exportedObject = peer
        connection.invalidationHandler = { [weak self] in self?.detach(peer) }
        connection.interruptionHandler = { [weak self] in self?.detach(peer) }
        connection.resume()
        return true
    }

    func stop() {
        transition { release in
            active = false
            controller?.closed = true
            controller = nil
            if let owner = accountSites.owner { accountSites.detach(owner) }
            gate.reset(release: release)
        }
    }

    private func detach(_ peer: Controller) {
        transition { release in
            accountSites.detach(peer)
            if peer === controller {
                gate.reset(release: release)
                controller = nil
            }
        }
    }

    private func receive(_ data: Data?, from peer: Controller) -> Data? {
        transition { release in
            guard active, !peer.closed, peer !== accountSites.owner,
                  controller == nil || controller === peer else { return nil }
            let command: FilterCommand?
            if let data {
                guard data.count <= 1024, let decoded = try? JSONDecoder().decode(FilterCommand.self, from: data)
                else { return nil }
                command = decoded
            } else {
                command = nil
            }
            let now = SiteFirewall.now
            let matches: (FilterSubject) -> Bool = { $0.matches(uid: peer.uid) }
            gate.expire(now: now, matches: matches, release: release)
            let accepted = command.map { gate.apply($0, now: now, matches: matches, release: release) } ?? true
            if accepted { controller = peer }
            return try? JSONEncoder().encode(FilterReply(accepted: accepted, rules: gate.receipts(now: now)))
        }
    }

    private func receiveSites(_ data: Data?, from peer: Controller) -> Data? {
        lock.withLock {
            guard active, peer !== controller, let data, data.count <= 32_768 else { return nil }
            do {
                let request = try JSONDecoder().decode(SiteFilterRequest.self, from: data)
                guard request.version == 2,
                      let accepted = accountSites.update(request.change, from: peer, subject: request.subject) else { return nil }
                let selected = request.subject.map { accountSites.processes[$0] ?? SiteFirewall() } ?? accountSites.sites
                return try JSONEncoder().encode(FilterReply(accepted: accepted, rules: [], sites: selected,
                    siteSubjects: Array(accountSites.processes.keys), accountActive: accountSites.sites.active))
            } catch { return nil }
        }
    }

    func expire() {
        transition { release in
            accountSites.expire()
            guard active, let controller else { return }
            gate.expire(now: SiteFirewall.now, matches: { $0.matches(uid: controller.uid) }, release: release)
        }
    }

    // A resume callback may re-enter the provider. Remove each flow before calling out.
    private func transition<T>(_ apply: ((Flow, ProcessRule) -> Void) -> T) -> T {
        var releases: [(Flow, ProcessRule)] = []
        let result = lock.withLock { apply { releases.append(($0, $1)) } }
        for (flow, rule) in releases { resume(flow, rule) }
        return result
    }

    func decide(_ flow: Flow, uid: uid_t, pid: Int, destination: () -> Destination) -> ProcessRule {
        lock.withLock {
            guard active, controller?.uid == uid || accountSites.owner?.uid == uid else { return .allow }
            let endpoint = destination()
            if accountSites.blocks(uid: uid, hostname: endpoint.hostname, endpointName: endpoint.endpointName, pid: pid) {
                return .block
            }
            guard controller?.uid == uid else { return .allow }
            return gate.decide(flow, pid: pid, address: endpoint.address, remotePort: endpoint.port,
                               now: SiteFirewall.now, matches: { $0.matches(uid: uid) })
        }
    }
}
