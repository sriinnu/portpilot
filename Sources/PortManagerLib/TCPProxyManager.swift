import Foundation

#if canImport(Network)
import Network

/// Source-IP admission policy, not client authentication or encryption.
/// Custom CIDRs opt into an all-interface listener; broad /0 policies expose it widely.
public enum ProxyAccessPolicy: Hashable, Sendable {
    case loopback
    case allowedCIDRs([String])

    public func validate() throws {
        switch self {
        case .loopback:
            return
        case .allowedCIDRs(let values):
            let cidrs = values.compactMap(ProxyCIDR.init)
            guard !values.isEmpty, cidrs.count == values.count else {
                throw ProxyError.invalidAccessPolicy("Enter one or more valid IPv4 or IPv6 CIDRs.")
            }
            guard cidrs.allSatisfy({ $0.prefixLength > 0 }) else {
                throw ProxyError.invalidAccessPolicy("All-address /0 policies are not allowed. Use narrow client CIDRs.")
            }
        }
    }

    public func permits(address: String) -> Bool {
        let host = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        switch self {
        case .loopback:
            return ProxyCIDR("127.0.0.0/8")?.contains(host) == true
                || ProxyCIDR("::1/128")?.contains(host) == true
        case .allowedCIDRs(let values):
            return values.compactMap(ProxyCIDR.init).contains { $0.contains(host) }
        }
    }

    public var displayName: String {
        switch self {
        case .loopback: return "This Mac only"
        case .allowedCIDRs(let values): return values.joined(separator: ", ")
        }
    }
}

public struct ProxySession: Identifiable, Hashable {
    public let id: UUID
    public let listenPort: Int
    public let targetHost: String
    public let targetPort: Int
    public let accessPolicy: ProxyAccessPolicy
    public let connectionLimit: Int
    public let idleTimeout: TimeInterval
    public let inspection: HTTPInspectionMode
    public let transport: InspectionTransport
    public let agentRoute: AgentRoute?
    public let certificate: LoopbackCertificate?
    let targetCertificate: LocalServiceCertificate?
    public let createdAt: Date
    public var isActive: Bool
    public var bytesForwarded: UInt64
    public var activeConnections: Int

    public init(
        id: UUID = UUID(), listenPort: Int, targetHost: String, targetPort: Int,
        accessPolicy: ProxyAccessPolicy = .loopback,
        connectionLimit: Int = 64, idleTimeout: TimeInterval = 300,
        inspection: HTTPInspectionMode = .off, transport: InspectionTransport = .plain,
        certificate: LoopbackCertificate? = nil, targetCertificate: LocalServiceCertificate? = nil,
        agentRoute: AgentRoute? = nil
    ) {
        self.id = id
        self.listenPort = listenPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.accessPolicy = accessPolicy
        self.connectionLimit = connectionLimit
        self.idleTimeout = idleTimeout
        self.inspection = inspection
        self.transport = transport
        self.agentRoute = agentRoute
        self.certificate = certificate
        self.targetCertificate = targetCertificate
        self.createdAt = Date()
        self.isActive = false
        self.bytesForwarded = 0
        self.activeConnections = 0
    }

    public static func == (lhs: ProxySession, rhs: ProxySession) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private final class ProxyConnectionPair {
    var flow: RelayFlow
    var id: UUID { flow.id }
    // The serial relay queue holds at most one receive completion in each direction.
    var pending: [() -> Void] = []
    let inbound: NWConnection
    let outbound: NWConnection
    let observer: HTTP1Observer?
    var handshake: RouteHandshake?
    var idleWorkItem: DispatchWorkItem?
    var isClosed = false
    var finishedDirections = Set<String>()
    var inboundReady = false

    init(inbound: NWConnection, outbound: NWConnection, history: HTTPInspectionBuffer?, source: String) {
        self.inbound = inbound
        self.outbound = outbound
        self.observer = history.map { HTTP1Observer(history: $0) }
        self.flow = RelayFlow(id: observer?.connectionID ?? UUID(), source: source)
    }
}

public final class TCPProxyManager {
    public static let shared = TCPProxyManager()

    private var listeners: [UUID: NWListener] = [:]
    private var connections: [UUID: [UUID: ProxyConnectionPair]] = [:]
    private var sessions: [UUID: ProxySession] = [:]
    private var controls: [UUID: RelayState] = [:]
    private var histories: [UUID: HTTPInspectionBuffer] = [:]
    private let queue = DispatchQueue(label: "com.portpilot.proxy", qos: .userInitiated)
    private let lock = NSLock()
    private let restrictCustomPolicyToLoopback: Bool

    public var onSessionUpdated: ((ProxySession) -> Void)?
    public var onError: ((UUID, String) -> Void)?
    public var onLog: ((String) -> Void)?

    public init() { restrictCustomPolicyToLoopback = false }

    /// Exercise admission policy without opening a wildcard test listener.
    /// Production custom policies retain their explicit all-interface behavior.
    internal init(loopbackOnlyForTesting: Bool) {
        restrictCustomPolicyToLoopback = loopbackOnlyForTesting
    }

    public func startProxy(
        listenPort: Int, targetHost: String, targetPort: Int,
        accessPolicy: ProxyAccessPolicy = .loopback,
        connectionLimit: Int = 64, idleTimeout: TimeInterval = 300,
        inspection: HTTPInspectionMode = .off, transport: InspectionTransport = .plain,
        targetCertificate: LocalServiceCertificate? = nil, agentRoute: AgentRoute? = nil
    ) throws -> ProxySession {
        guard (1...65_535).contains(listenPort) else { throw ProxyError.invalidPort(listenPort) }
        guard (1...65_535).contains(targetPort) else { throw ProxyError.invalidPort(targetPort) }
        guard (1...4_096).contains(connectionLimit) else { throw ProxyError.invalidConnectionLimit(connectionLimit) }
        guard idleTimeout >= 1 else { throw ProxyError.invalidIdleTimeout(idleTimeout) }
        try accessPolicy.validate()
        if let route = agentRoute {
            guard targetHost == "127.0.0.1", route.gatewayPort == targetPort, route.port == listenPort,
                  accessPolicy == .loopback, inspection == .off, transport == .plain else {
                throw ProxyError.invalidAccessPolicy("Agent routes require an opaque loopback relay.")
            }
        }
        if targetCertificate != nil && !transport.targetUsesTLS { throw ProxyError.invalidServiceCertificate }
        if inspection != .off || transport.usesTLS {
            guard inspection != .off, accessPolicy == .loopback, targetHost == "127.0.0.1",
                  listenPort != targetPort, connectionLimit <= 64 else {
                throw ProxyError.invalidInspection
            }
        }

        let port = NWEndpoint.Port(rawValue: UInt16(listenPort))!
        let endpoint = transport.usesTLS ? try LoopbackHTTPS() : nil
        let parameters = endpoint?.parameters ?? NWParameters.tcp
        parameters.allowLocalEndpointReuse = true

        let listener: NWListener
        do {
            switch accessPolicy {
            case .loopback:
                parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
                listener = try NWListener(using: parameters)
            case .allowedCIDRs:
                if restrictCustomPolicyToLoopback {
                    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
                    listener = try NWListener(using: parameters)
                } else {
                    listener = try NWListener(using: parameters, on: port)
                }
            }
        } catch {
            throw ProxyError.listenerFailed(error.localizedDescription)
        }

        let session = ProxySession(
            listenPort: listenPort, targetHost: targetHost, targetPort: targetPort,
            accessPolicy: accessPolicy, connectionLimit: connectionLimit, idleTimeout: idleTimeout,
            inspection: inspection, transport: transport, certificate: endpoint?.certificate,
            targetCertificate: targetCertificate, agentRoute: agentRoute
        )

        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                guard var readySession = self.sessions[session.id] else {
                    self.lock.unlock()
                    return
                }
                readySession.isActive = true
                self.sessions[session.id] = readySession
                self.controls[session.id]?.record(.ready)
                self.lock.unlock()
                DispatchQueue.main.async {
                    self.onSessionUpdated?(readySession)
                    self.onLog?("Proxy listening (\(accessPolicy.displayName)) on port \(listenPort) → \(targetHost):\(targetPort)")
                }
            case .failed(let error):
                DispatchQueue.main.async { self.onError?(session.id, "Listener failed: \(error.localizedDescription)") }
                self.stopProxy(id: session.id)
            case .cancelled:
                DispatchQueue.main.async { self.onLog?("Proxy on port \(listenPort) cancelled") }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] inbound in
            self?.handleNewConnection(inbound, sessionID: session.id)
        }

        lock.lock()
        guard !sessions.values.contains(where: {
            ($0.agentRoute != nil && $0.targetPort == listenPort) ||
            (agentRoute != nil && $0.listenPort == targetPort)
        }) else {
            lock.unlock()
            listener.cancel()
            throw ProxyError.invalidAccessPolicy("Choose a gateway outside PortPilot. Route chaining is disabled.")
        }
        sessions[session.id] = session
        controls[session.id] = RelayState()
        if inspection != .off { histories[session.id] = HTTPInspectionBuffer(mode: inspection) }
        connections[session.id] = [:]
        listeners[session.id] = listener
        lock.unlock()
        DispatchQueue.main.async { self.onSessionUpdated?(session) }
        listener.start(queue: queue)
        return session
    }

    public func stopProxy(id: UUID) {
        lock.lock()
        let listener = listeners.removeValue(forKey: id)
        let pairs = Array((connections.removeValue(forKey: id) ?? [:]).values)
        let session = sessions.removeValue(forKey: id)
        controls.removeValue(forKey: id)
        histories.removeValue(forKey: id)
        for pair in pairs { pair.isClosed = true }
        lock.unlock()

        listener?.cancel()
        for pair in pairs {
            pair.idleWorkItem?.cancel()
            pair.inbound.cancel()
            pair.outbound.cancel()
        }
        if var session {
            session.isActive = false
            session.activeConnections = 0
            DispatchQueue.main.async { self.onSessionUpdated?(session) }
        }
    }

    public func stopAll() {
        lock.lock()
        let ids = Array(sessions.keys)
        lock.unlock()
        for id in ids { stopProxy(id: id) }
    }

    public func getActiveSessions() -> [ProxySession] {
        lock.lock()
        defer { lock.unlock() }
        return Array(sessions.values).filter(\.isActive)
    }

    public func getSession(id: UUID) -> ProxySession? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    public func networkSnapshot(id: UUID) -> RelaySnapshot? {
        lock.withLock {
            controls[id]?.sites.expirePermits()
            guard let state = controls[id], let pairs = connections[id] else { return nil }
            return RelaySnapshot(sites: state.sites, policy: state.policy, recording: state.recording, deniedSources: state.deniedSources,
                                 flows: pairs.values.map(\.flow).sorted { $0.acceptedAt < $1.acceptedAt },
                                 events: state.events, evicted: state.evicted)
        }
    }

    /// Serialize the policy boundary with receive, send and FIN. Previously enqueued writes can still drain.
    public func apply(_ action: RelayAction, to id: UUID) throws {
        try queue.sync {
            var drop: [ProxyConnectionPair] = []
            var resume: [ProxyConnectionPair] = []
            try lock.withLock {
                guard sessions[id]?.isActive == true, var state = controls[id],
                      let pairs = connections[id] else { throw RelayControlError.unavailable }
                switch action {
                case .setPolicy(let policy):
                    guard state.policy != policy else { return }
                    state.policy = policy
                    switch policy {
                    case .blocked:
                        state.record(.blocked)
                        drop = Array(pairs.values)
                    case .paused:
                        state.record(.paused)
                    case .forwarding:
                        state.record(.forwarding)
                        resume = pairs.values.filter { !$0.flow.paused }
                    }
                case .pause(let key), .resume(let key):
                    guard let pair = pairs[key] else { throw RelayControlError.ended }
                    if case .pause = action {
                        guard !pair.flow.paused else { return }
                        pair.flow.paused = true
                        state.record(.paused, flow: pair.flow)
                    } else {
                        guard pair.flow.paused else { return }
                        pair.flow.paused = false
                        state.record(.forwarding, flow: pair.flow)
                        if state.policy == .forwarding { resume = [pair] }
                    }
                case .disconnect(let key):
                    guard let pair = pairs[key] else { throw RelayControlError.ended }
                    drop = [pair]
                case .denySource(let input):
                    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !state.deniedSources.contains(value) else { return }
                    guard state.deniedSources.count < 64, value.utf8.count <= 64,
                          (try? ProxyAccessPolicy.allowedCIDRs([value]).validate()) != nil else {
                        throw RelayControlError.invalidSource
                    }
                    state.deniedSources.append(value)
                    state.record(.ruleAdded, source: value)
                    drop = pairs.values.filter { state.denies($0.flow.source) }
                case .allowSource(let value):
                    guard let index = state.deniedSources.firstIndex(of: value) else { return }
                    state.deniedSources.remove(at: index)
                    state.record(.ruleRemoved, source: value)
                case .site(let change):
                    guard sessions[id]?.agentRoute != nil, state.sites.apply(change) else { throw RelayControlError.invalidSite }
                    state.record(.sitesChanged)
                case .recordEvents(let enabled):
                    state.recording = enabled
                case .clearEvents:
                    state.clearEvents()
                }
                controls[id] = state
            }
            for pair in drop { closePair(pair, sessionID: id, reason: .disconnected) }
            for pair in resume {
                let pending = pair.pending
                pair.pending.removeAll()
                for forward in pending { forward() }
            }
        }
    }

    /// Paths require explicit opt-in both at capture and when granting access.
    public func httpReader(id: UUID, includingPaths: Bool = false) -> HTTPInspectionReader {
        HTTPInspectionReader { [weak self] in
            self?.history(for: id)?.snapshot(includingPaths: includingPaths)
        }
    }

    public func clearHTTPHistory(id: UUID) {
        history(for: id)?.clear()
    }

    /// Local inspection only. No path or summary reader can access message contents.
    public func httpDetails(id: UUID, exchange: UUID) -> HTTPExchangeDetails? {
        history(for: id)?.details(for: exchange)
    }

    private func history(for id: UUID) -> HTTPInspectionBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return histories[id]
    }

    private func handleNewConnection(_ inbound: NWConnection, sessionID: UUID) {
        let remoteAddress: String
        if case .hostPort(let host, _) = inbound.endpoint {
            remoteAddress = String(describing: host)
        } else {
            remoteAddress = ""
        }

        lock.lock()
        guard let session = sessions[sessionID], session.isActive, let state = controls[sessionID] else {
            lock.unlock()
            inbound.cancel()
            return
        }
        let recording = state.recording
        let rejection: RelayEvent.Kind?
        if !session.accessPolicy.permits(address: remoteAddress) { rejection = .accessDenied }
        else if state.policy != .forwarding { rejection = .policyDenied }
        else if state.denies(remoteAddress) { rejection = .sourceDenied }
        else if (connections[sessionID]?.count ?? session.connectionLimit) >= session.connectionLimit { rejection = .limitReached }
        else { rejection = nil }
        if let rejection {
            controls[sessionID]?.record(rejection, source: remoteAddress)
            lock.unlock()
            if recording { DispatchQueue.main.async { self.onLog?("Rejected proxy client") } }
            inbound.cancel()
            return
        }

        let targetPort = NWEndpoint.Port(rawValue: UInt16(session.targetPort))!
        let parameters = session.transport.targetUsesTLS
            ? LoopbackHTTPS.targetParameters(certificate: session.targetCertificate) : NWParameters.tcp
        let outbound = NWConnection(host: NWEndpoint.Host(session.targetHost), port: targetPort, using: parameters)
        let pair = ProxyConnectionPair(inbound: inbound, outbound: outbound, history: histories[sessionID], source: remoteAddress)
        if let route = session.agentRoute, controls[sessionID]?.sites.active == true {
            pair.handshake = RouteHandshake(route.gateway)
        }
        connections[sessionID]?[pair.id] = pair
        controls[sessionID]?.record(.admitted, flow: pair.flow)
        var updated = session
        updated.activeConnections = connections[sessionID]?.count ?? 0
        sessions[sessionID] = updated
        lock.unlock()

        DispatchQueue.main.async {
            if recording { self.onLog?("Accepted proxy client") }
            self.onSessionUpdated?(updated)
        }
        resetIdleTimer(pair, sessionID: sessionID, timeout: session.idleTimeout)

        inbound.stateUpdateHandler = { [weak self, weak pair] state in
            guard let self, let pair else { return }
            switch state {
            case .ready:
                pair.inboundReady = true
                if session.transport.usesTLS {
                    // Don't open the target connection for failed client handshakes.
                    guard self.getSession(id: sessionID)?.isActive == true else { return }
                    pair.outbound.start(queue: self.queue)
                    return
                }
                self.relay(from: pair.inbound, to: pair.outbound, pair: pair, sessionID: sessionID, label: "client→target")
            case .waiting where session.transport.usesTLS, .failed:
                // Once ready, outstanding receive/send callbacks own cleanup
                // so a state notification cannot discard buffered final bytes.
                if !pair.inboundReady {
                    if session.transport.usesTLS {
                        self.history(for: sessionID)?.stopped(.clientTLS, pending: [])
                    }
                    self.closePair(pair, sessionID: sessionID, reason: .failed)
                }
            case .cancelled:
                if !pair.inboundReady { self.closePair(pair, sessionID: sessionID) }
            default: break
            }
        }
        outbound.stateUpdateHandler = { [weak self, weak pair] state in
            guard let self, let pair else { return }
            switch state {
            case .ready:
                self.lock.withLock {
                    pair.flow.targetReady = true
                    self.controls[sessionID]?.record(.targetReady, flow: pair.flow)
                }
                if session.transport.usesTLS {
                    if session.inspection == .details {
                        pair.observer?.clientTLS = LoopbackHTTPS.handshake(pair.inbound)
                        if session.transport.targetUsesTLS {
                            pair.observer?.serviceTLS = LoopbackHTTPS.handshake(pair.outbound)
                        }
                    }
                    self.relay(from: pair.inbound, to: pair.outbound, pair: pair, sessionID: sessionID, label: "client→target")
                }
                self.relay(from: pair.outbound, to: pair.inbound, pair: pair, sessionID: sessionID, label: "target→client")
            // A refused local gateway or rejected TLS certificate can remain in .waiting indefinitely.
            case .waiting where session.transport.usesTLS || session.agentRoute != nil, .failed:
                if !pair.flow.targetReady {
                    if session.inspection != .off {
                        let reason: HTTPInspectionGap = session.transport.targetUsesTLS ? .targetTLS : .targetUnavailable
                        self.history(for: sessionID)?.stopped(reason, pending: [])
                    }
                    self.closePair(pair, sessionID: sessionID, reason: .failed)
                }
            case .cancelled:
                if !pair.flow.targetReady { self.closePair(pair, sessionID: sessionID) }
            default: break
            }
        }

        inbound.start(queue: queue)
        if !session.transport.usesTLS { outbound.start(queue: queue) }
    }

    private func relay(
        from source: NWConnection, to destination: NWConnection,
        pair: ProxyConnectionPair, sessionID: UUID, label: String
    ) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak pair] data, context, contextComplete, error in
            guard let self, let pair else { return }
            let isComplete = contextComplete && context?.isFinal == true
            let forward = { [weak self, weak pair] in
                guard let self, let pair, self.lock.withLock({ !pair.isClosed }) else { return }
                self.forward(data, isComplete: isComplete, error: error, from: source, to: destination,
                             pair: pair, sessionID: sessionID, label: label)
            }
            if self.lock.withLock({ pair.flow.paused || self.controls[sessionID]?.policy == .paused }) {
                pair.pending.append(forward)
            } else {
                forward()
            }
        }
    }

    private func forward(_ input: Data?, isComplete: Bool, error: NWError?,
                         from source: NWConnection, to destination: NWConnection,
                         pair: ProxyConnectionPair, sessionID: UUID, label: String) {
        var data = input
        if let input, !input.isEmpty,
           let step = pair.handshake?.receive(input, fromClient: source === pair.inbound) {
            switch step {
            case .more:
                if isComplete || error != nil { closePair(pair, sessionID: sessionID, reason: .failed) }
                else { relay(from: source, to: destination, pair: pair, sessionID: sessionID, label: label) }
                return
            case .unsupported:
                _ = lock.withLock { controls[sessionID]?.sites.blocks(nil, rejectUnnamed: true) }
                closePair(pair, sessionID: sessionID, reason: .unsupportedTunnel)
                return
            case .gatewayFailed:
                closePair(pair, sessionID: sessionID, reason: .failed)
                return
            case .send(let bytes, let host):
                if let host, lock.withLock({ controls[sessionID]?.sites.blocks(host, rejectUnnamed: true) != false }) {
                    closePair(pair, sessionID: sessionID, reason: .siteDenied)
                    return
                }
                data = bytes
            case .established(let bytes):
                pair.handshake = nil
                data = bytes
            }
        }
        if let data, !data.isEmpty {
            guard lock.withLock({ !pair.isClosed && connections[sessionID]?[pair.id] != nil }) else { return }
            let byteCount = UInt64(data.count)
            self.resetIdleTimer(pair, sessionID: sessionID, timeout: self.sessionIdleTimeout(sessionID))
            // Keep all bytes and FIN in one stream context so final EOF
            // cannot be scheduled ahead of previously enqueued messages.
            destination.send(content: data, contentContext: .defaultStream, isComplete: isComplete && error == nil,
                             completion: .contentProcessed { [weak self, weak pair] sendError in
                guard let self, let pair else { return }
                if let sendError {
                    DispatchQueue.main.async { self.onLog?("Send error (\(label)): \(sendError.localizedDescription)") }
                    self.closePair(pair, sessionID: sessionID, reason: .failed)
                    return
                }
                // A successful send completion confirms local transport processing.
                // Count it before recording a terminal event, even with a receive error.
                let counted = self.lock.withLock {
                    guard !pair.isClosed, self.sessions[sessionID] != nil else { return false }
                    self.sessions[sessionID]?.bytesForwarded += byteCount
                    if source === pair.inbound { pair.flow.toTarget += byteCount }
                    else { pair.flow.toClient += byteCount }
                    return true
                }
                guard counted else { return }
                if let error {
                    DispatchQueue.main.async { self.onLog?("Receive error (\(label)): \(error.localizedDescription)") }
                    self.closePair(pair, sessionID: sessionID, reason: .failed)
                } else if isComplete {
                    self.didFinishDirection(pair, sessionID: sessionID, label: label)
                } else {
                    self.relay(from: source, to: destination, pair: pair, sessionID: sessionID, label: label)
                }
            })
            // Both receive handlers and closePair run on the serial relay queue.
            // Observe after enqueueing the original bytes, never reserialize the message.
            pair.observer?.observe(data, fromClient: source === pair.inbound)
            if isComplete && error == nil { pair.observer?.endOfStream(fromClient: source === pair.inbound) }
        } else if let error {
            DispatchQueue.main.async { self.onLog?("Receive error (\(label)): \(error.localizedDescription)") }
            self.closePair(pair, sessionID: sessionID, reason: .failed)
        } else if isComplete {
            pair.observer?.endOfStream(fromClient: source === pair.inbound)
            self.finishDirection(to: destination, pair: pair, sessionID: sessionID, label: label)
        } else {
            self.relay(from: source, to: destination, pair: pair, sessionID: sessionID, label: label)
        }
    }

    /// TCP EOF closes only this write direction; the peer may still owe a response.
    private func finishDirection(to destination: NWConnection, pair: ProxyConnectionPair,
                                 sessionID: UUID, label: String) {
        destination.send(content: nil, contentContext: .defaultStream, isComplete: true,
                         completion: .contentProcessed { [weak self, weak pair] error in
            guard let self, let pair else { return }
            if error != nil {
                self.closePair(pair, sessionID: sessionID, reason: .failed)
                return
            }
            self.didFinishDirection(pair, sessionID: sessionID, label: label)
        })
    }

    private func didFinishDirection(_ pair: ProxyConnectionPair, sessionID: UUID, label: String) {
        lock.lock()
        pair.finishedDirections.insert(label)
        let complete = pair.finishedDirections.count == 2
        lock.unlock()
        if complete { closePair(pair, sessionID: sessionID) }
    }

    private func sessionIdleTimeout(_ sessionID: UUID) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return sessions[sessionID]?.idleTimeout ?? 1
    }

    private func resetIdleTimer(_ pair: ProxyConnectionPair, sessionID: UUID, timeout: TimeInterval) {
        let item = DispatchWorkItem { [weak self, weak pair] in
            guard let self, let pair else { return }
            DispatchQueue.main.async { self.onLog?("Closed idle proxy connection") }
            self.closePair(pair, sessionID: sessionID, reason: .idle)
        }
        lock.lock()
        guard !pair.isClosed, connections[sessionID]?[pair.id] != nil else {
            lock.unlock()
            return
        }
        let previous = pair.idleWorkItem
        pair.idleWorkItem = item
        lock.unlock()
        previous?.cancel()
        queue.asyncAfter(deadline: .now() + timeout, execute: item)
    }

    private func closePair(_ pair: ProxyConnectionPair, sessionID: UUID, reason: RelayEvent.Kind = .closed) {
        lock.lock()
        guard !pair.isClosed, connections[sessionID]?.removeValue(forKey: pair.id) != nil else {
            lock.unlock()
            return
        }
        pair.isClosed = true
        controls[sessionID]?.record(reason, flow: pair.flow)
        pair.idleWorkItem?.cancel()
        var updated = sessions[sessionID]
        if updated != nil {
            updated!.activeConnections = connections[sessionID]?.count ?? 0
            sessions[sessionID] = updated!
        }
        lock.unlock()

        pair.observer?.finish(clean: false)
        cancelAndRetainUntilCompleted(pair.inbound)
        cancelAndRetainUntilCompleted(pair.outbound)
        if let updated { DispatchQueue.main.async { self.onSessionUpdated?(updated) } }
    }

    private func cancelAndRetainUntilCompleted(_ connection: NWConnection) {
        if case .cancelled = connection.state {
            connection.stateUpdateHandler = nil
            return
        }
        // Network requires callers to retain connection state until cancellation
        // completes; releasing immediately can discard a queued final response.
        connection.stateUpdateHandler = { state in
            if case .cancelled = state { connection.stateUpdateHandler = nil }
        }
        connection.cancel()
    }

    deinit { stopAll() }
}

public enum ProxyError: LocalizedError {
    case invalidPort(Int)
    case invalidConnectionLimit(Int)
    case invalidIdleTimeout(TimeInterval)
    case invalidAccessPolicy(String)
    case invalidInspection
    case tlsIdentity
    case invalidServiceCertificate
    case listenerFailed(String)
    case connectionFailed(String)
    case sessionNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port): return "Invalid port number: \(port)"
        case .invalidConnectionLimit(let limit): return "Invalid proxy connection limit: \(limit)"
        case .invalidIdleTimeout(let timeout): return "Invalid proxy idle timeout: \(timeout)"
        case .invalidAccessPolicy(let reason): return "Invalid proxy access policy: \(reason)"
        case .invalidInspection: return "HTTP inspection requires two different ports on 127.0.0.1 and at most 64 clients."
        case .tlsIdentity: return "Could not create an in-memory HTTPS identity. The relay was not started."
        case .invalidServiceCertificate: return "Choose one public localhost server certificate in PEM format for an HTTPS target."
        case .listenerFailed(let reason): return "Failed to start listener: \(reason)"
        case .connectionFailed(let reason): return "Connection failed: \(reason)"
        case .sessionNotFound(let id): return "Proxy session not found: \(id)"
        }
    }
}

#endif // canImport(Network)
