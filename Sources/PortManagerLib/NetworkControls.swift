import Foundation

#if canImport(Network)
/// Routes proxy-aware children through a user-supplied loopback gateway.
/// The label is for display only and never enters a shell or gateway handshake.
public struct AgentRoute: Sendable {
    public enum Gateway: String, CaseIterable, Sendable {
        case http = "HTTP CONNECT"
        case socks5 = "SOCKS5"
    }

    public let name: String
    public let gateway: Gateway
    public let port: Int
    public let gatewayPort: Int

    public init(name: String, gateway: Gateway, port: Int, gatewayPort: Int) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.utf8.count <= 64, !label.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }) else { throw ProxyError.invalidAccessPolicy("Enter a short, single-line route name.") }
        guard (1024...65535).contains(port) else { throw ProxyError.invalidPort(port) }
        guard (1...65535).contains(gatewayPort), port != gatewayPort else { throw ProxyError.invalidPort(gatewayPort) }
        self.name = label
        self.gateway = gateway
        self.port = port
        self.gatewayPort = gatewayPort
    }

    public var launchPrefix: String {
        let proxy = "\(gateway == .http ? "http" : "socks5h")://127.0.0.1:\(port)"
        let variables = ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"]
        return "/usr/bin/env " + variables.map { "\($0)=\(proxy)" }.joined(separator: " ")
            + " no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1"
    }
}

/// Scope is one running PortPilot listener. The alert list never enters this policy.
public enum RelayPolicy: String, Codable, Sendable {
    case forwarding, paused, blocked
}

public enum RelayAction: Sendable {
    case setPolicy(RelayPolicy)
    case pause(UUID), resume(UUID), disconnect(UUID)
    case denySource(String), allowSource(String)
    case site(SiteFirewall.Change)
    case recordEvents(Bool)
    case clearEvents
}

public enum RelayControlError: LocalizedError {
    case unavailable, ended, invalidSource, invalidSite
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "This listener is no longer active."
        case .ended: return "That connection has ended."
        case .invalidSource: return "Enter an IP address or a nonzero CIDR prefix. Each listener supports 64 rules."
        case .invalidSite: return "Check the current site policy, hostname and limits of 64 rules and 16 exceptions."
        }
    }
}

public struct RelayFlow: Identifiable, Sendable {
    public let id: UUID
    public let source: String
    public let acceptedAt = Date()
    public internal(set) var paused = false
    public internal(set) var targetReady = false
    public internal(set) var toTarget: UInt64 = 0
    public internal(set) var toClient: UInt64 = 0
}

public struct RelayEvent: Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ready, admitted, targetReady, accessDenied, limitReached, policyDenied, sourceDenied
        case forwarding, paused, blocked, disconnected, closed, idle, failed
        case ruleAdded, ruleRemoved, siteDenied, unsupportedTunnel, sitesChanged
    }

    public let id = UUID()
    public let date = Date()
    public let kind: Kind
    public let connectionID: UUID?
    public let source: String?
    public let bytes: UInt64
}

public struct RelaySnapshot: Sendable {
    let sites: SiteFirewall
    public let policy: RelayPolicy
    public let recording: Bool
    public let deniedSources: [String]
    public let flows: [RelayFlow]
    public let events: [RelayEvent]
    public let evicted: Int
}

struct RelayState {
    var sites = SiteFirewall()
    var policy = RelayPolicy.forwarding
    var recording = true
    var deniedSources: [String] = []
    private(set) var events: [RelayEvent] = []
    private(set) var evicted = 0

    func denies(_ source: String) -> Bool {
        !deniedSources.isEmpty && ProxyAccessPolicy.allowedCIDRs(deniedSources).permits(address: source)
    }

    mutating func record(_ kind: RelayEvent.Kind, flow: RelayFlow? = nil, source: String? = nil) {
        guard recording else { return }
        if events.count == 256 {
            events.removeFirst()
            evicted += 1
        }
        events.append(RelayEvent(kind: kind, connectionID: flow?.id, source: flow?.source ?? source,
                                 bytes: (flow?.toTarget ?? 0) + (flow?.toClient ?? 0)))
    }

    mutating func clearEvents() {
        events.removeAll()
        evicted = 0
    }
}
#endif
