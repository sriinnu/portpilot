import Foundation

/// Shared, side-effect-free wording for monitoring chrome. Freshness and
/// severity are separate: an absent finding never makes a paused scan current.
public struct MonitoringPresentation: Equatable, Sendable {
    public let status: ThreatMonitoringStatus
    public let highestSeverity: ThreatSeverity?
    public let pollInterval: TimeInterval

    public init(status: ThreatMonitoringStatus, highestSeverity: ThreatSeverity?, pollInterval: TimeInterval) {
        self.status = status
        self.highestSeverity = highestSeverity
        self.pollInterval = pollInterval
    }

    public var headline: String {
        switch status {
        case .paused: return "Threat monitoring paused"
        case .pending: return "Waiting for first threat check"
        case .degraded: return "Threat monitoring degraded"
        case .current:
            switch highestSeverity {
            case .critical: return "Critical findings to review"
            case .warning: return "Findings need review"
            case .info: return "Informational findings to review"
            case nil: return "No findings in latest check"
            }
        }
    }

    public var compactLabel: String {
        switch status {
        case .paused: return "Threat monitor paused"
        case .pending: return "Threat check pending"
        case .degraded: return "Threat monitor degraded"
        case .current: return "Threat monitor active"
        }
    }

    public var cadenceLabel: String {
        switch status {
        case .paused: return "Checks paused"
        case .pending: return "Awaiting successful check"
        case .degraded: return "Last result may be stale"
        case .current:
            guard pollInterval.isFinite, pollInterval > 0 else { return "Threat check interval unavailable" }
            return String(format: "Threat checks every %.0fs", pollInterval)
        }
    }
}

/// Routing only; frontends decide how to present the destination.
public enum NotificationReviewDestination: Equatable, Sendable {
    case security

    public static let openSecurityAction = "OPEN_SECURITY_ACTION"
    public static let threatCategory = "THREAT_ALERT"

    public static func resolve(categoryIdentifier: String, actionIdentifier: String, isDefaultAction: Bool) -> Self? {
        let reviewCategory = categoryIdentifier == threatCategory || categoryIdentifier == "CONNECTION_ALERT"
        guard reviewCategory else { return nil }
        if isDefaultAction || actionIdentifier == openSecurityAction || actionIdentifier == "VIEW_CONNECTIONS_ACTION" {
            return .security
        }
        return nil
    }
}

public enum LoginItemStatus: Equatable, Sendable {
    case enabled, disabled, requiresApproval, unavailable

    public var toggleValue: Bool { self == .enabled || self == .requiresApproval }

    public var detail: String {
        switch self {
        case .enabled: return "Enabled in macOS Login Items."
        case .disabled: return "Launch at login is off."
        case .requiresApproval: return "Waiting for approval in macOS Login Items."
        case .unavailable: return "macOS cannot find this app's login item. Check the installed app."
        }
    }
}

public protocol LoginItemService {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

/// Always reports the service's actual state after the request, including an
/// unchanged state after failure. No requested Boolean is treated as success.
public struct LoginItemChangeResult: Equatable, Sendable {
    public let status: LoginItemStatus
    public let errorMessage: String?

    public static func apply(enabled: Bool, service: any LoginItemService) -> Self {
        var errorMessage: String?
        do {
            if enabled {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        return Self(status: service.status, errorMessage: errorMessage)
    }
}

extension ProcessTerminationOutcome {
    public var userFacingDescription: String {
        switch self {
        case .terminated: return "Process exited"
        case .alreadyExited: return "Process had already exited"
        case .invalidPID: return "Invalid or protected process ID"
        case .permissionDenied: return "Permission denied"
        case .identityUnavailable: return "Process identity unavailable; refresh before trying again"
        case .identityMismatch: return "PID now belongs to a different process; refresh before trying again"
        case .signalFailed(let code): return "Signal failed (errno \(code))"
        case .probeFailed(let code): return "Process status unavailable (errno \(code))"
        case .survived: return "Process still running after termination attempt"
        case .cancelled: return "Termination cancelled before further signals"
        }
    }
}

/// Filters the displayed snapshot only. Never resolves endpoints or treats a
/// PID search as an identity check for a process action.
struct ConnectionSearch: Equatable {
    enum Field: String, CaseIterable {
        case all = "All fields", pid = "PID", local = "Local port", remote = "Remote port"
    }

    var field: Field = .all
    var query = ""
    var alertsOnly = false

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var validation: String? {
        guard field != .all, !term.isEmpty else { return nil }
        let value = term.utf8.allSatisfy { (48...57).contains($0) } ? Int(term) ?? 0 : 0
        if field == .pid { return (1...Int(Int32.max)).contains(value) ? nil : "Enter a positive process ID." }
        return (1...65535).contains(value) ? nil : "Enter a port from 1 to 65535."
    }

    func results(in snapshot: [EstablishedConnection]) -> [EstablishedConnection] {
        guard validation == nil else { return [] }
        let text = term
        let number = Int(text)
        return snapshot.filter { row in
            guard !alertsOnly || row.isBlocklisted else { return false }
            guard !text.isEmpty else { return true }
            switch field {
            case .all:
                return row.processName.localizedCaseInsensitiveContains(text) || String(row.pid).contains(text)
                    || row.localAddress.localizedCaseInsensitiveContains(text)
                    || row.remoteAddress.localizedCaseInsensitiveContains(text)
            case .pid: return row.pid == number
            case .local: return Self.port(row.localAddress) == number
            case .remote: return Self.port(row.remoteAddress) == number
            }
        }
    }

    // lsof prints IPv6 endpoints as [address]:port. A bare IPv6 suffix
    // must not be interpreted as a port number.
    static func port(_ endpoint: String) -> Int? {
        guard let colon = endpoint.lastIndex(of: ":"), colon != endpoint.startIndex else { return nil }
        let host = endpoint[..<colon]
        guard host.first == "[" ? host.last == "]" : !host.contains(":") else { return nil }
        let suffix = endpoint[endpoint.index(after: colon)...]
        guard suffix.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(suffix), (1...65535).contains(value) else { return nil }
        return value
    }
}

/// Search the bounded, already-redacted history. Unmatched destination names
/// are never available here, including when a parent rule matched a subdomain.
struct SiteDecisionSearch: Equatable {
    var query = ""
    var outcome: SiteFirewall.Decision.Outcome?

    func results(in history: [SiteFirewall.Decision]) -> [SiteFirewall.Decision] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return history.reversed().filter { row in
            (outcome == nil || row.outcome == outcome)
                && (term.isEmpty || row.rule?.localizedCaseInsensitiveContains(term) == true)
        }
    }
}
