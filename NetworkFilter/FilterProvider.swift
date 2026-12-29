import NetworkExtension
import Network
#if SWIFT_PACKAGE
@testable import PortManagerLib
#endif

final class FilterProvider: NEFilterDataProvider, NSXPCListenerDelegate {
    private let lock = NSLock()
    private var listener: NSXPCListener?
    private var timer: DispatchSourceTimer?
    private var session: FilterSession<NEFilterFlow>?

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        guard let service = FilterIdentity.service else {
            completionHandler(CocoaError(.executableNotLoadable))
            return
        }
        // The default action excludes loopback. Match the two local destinations explicitly.
        let rules = [("127.0.0.1", 32), ("::1", 128)].map { host, prefix in
            let rule: NENetworkRule
            if #available(macOS 15, *) {
                let endpoint = Network.NWEndpoint.hostPort(host: .init(host), port: .any)
                rule = NENetworkRule(remoteNetworkEndpoint: endpoint, remotePrefix: prefix,
                                     localNetworkEndpoint: nil, localPrefix: 0, protocol: .any, direction: .outbound)
            } else {
                let endpoint = NWHostEndpoint(hostname: host, port: "0")
                rule = NENetworkRule(remoteNetwork: endpoint, remotePrefix: prefix,
                                     localNetwork: nil, localPrefix: 0, protocol: .any, direction: .outbound)
            }
            return NEFilterRule(networkRule: rule, action: .filterData)
        }
        let listener = NSXPCListener(machServiceName: service)
        listener.delegate = self
        let pending = lock.withLock {
            guard self.listener == nil else { return false }
            self.listener = listener
            return true
        }
        guard pending else {
            completionHandler(CocoaError(.executableLoad))
            return
        }
        apply(NEFilterSettings(rules: rules, defaultAction: .filterData)) { [self] error in
            let started = self.lock.withLock {
                guard self.listener === listener else { return false }
                guard error == nil else { self.listener = nil; return false }
                let session = FilterSession<NEFilterFlow> { [weak self] flow, rule in
                    let verdict: NEFilterNewFlowVerdict = rule == .block ? .drop() : .allow()
                    self?.resumeFlow(flow, with: verdict)
                }
                self.session = session
                let tick = DispatchSource.makeTimerSource()
                tick.schedule(deadline: .now() + 1, repeating: 1)
                tick.setEventHandler { [weak session] in session?.expire() }
                self.timer = tick
                tick.resume()
                listener.resume()
                return true
            }
            if !started { listener.invalidate() }
            completionHandler(started ? nil : error ?? CocoaError(.userCancelled))
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        let old = lock.withLock {
            defer { listener = nil; timer = nil; session = nil }
            return (listener, timer, session)
        }
        old.0?.invalidate()
        old.1?.cancel()
        old.2?.stop()
        completionHandler()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard FilterIdentity.require(FilterIdentity.host, on: connection),
              let current = lock.withLock({ self.listener === listener ? session : nil }) else { return false }
        return current.attach(connection)
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard flow.direction == .outbound, let socket = flow as? NEFilterSocketFlow,
              let bytes = flow.sourceProcessAuditToken, bytes.count == MemoryLayout<audit_token_t>.size else { return .allow() }
        let token = bytes.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let uid = audit_token_to_euid(token)
        let pid = Int(audit_token_to_pid(token))
        guard let current = lock.withLock({ session }) else { return .allow() }
        let result = current.decide(flow, uid: uid, pid: pid) {
            var address: String?
            var endpointName: String?
            var port: Int?
            if #available(macOS 15, *) {
                if case .hostPort(let host, let number) = socket.remoteFlowEndpoint {
                    if case .name(let name, _) = host { endpointName = name }
                    address = String(describing: host)
                    port = Int(number.rawValue)
                }
            } else if let endpoint = socket.remoteEndpoint as? NWHostEndpoint {
                address = endpoint.hostname
                endpointName = endpoint.hostname
                port = Int(endpoint.port)
            }
            return .init(address: address, port: port, hostname: socket.remoteHostname, endpointName: endpointName)
        }
        switch result {
        case .pause: return .pause()
        case .block: return .drop()
        case .allow: return .allow()
        }
    }
}
