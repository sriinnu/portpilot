import Foundation
import Combine
import NetworkExtension
import SystemExtensions
#if SWIFT_PACKAGE
@testable import PortManagerLib
#endif

// Exercise the preference round trip in memory without an installed filter.
@MainActor protocol FilterPreferences: AnyObject {
    var providerConfiguration: NEFilterProviderConfiguration? { get set }
    var localizedDescription: String? { get set }
    var isEnabled: Bool { get set }
    func loadFromPreferences() async throws
    func saveToPreferences() async throws
}

extension NEFilterManager: FilterPreferences {}

// The site and process panels control the same macOS preferences singleton.
// Keep each load/save/readback together, including the preceding OS approval.
@MainActor
private final class FilterPreferenceCoordinator {
    static let shared = FilterPreferenceCoordinator()
    private var owner: UUID?
    private var readers: [CheckedContinuation<Void, Never>] = []

    func begin() -> UUID? {
        guard owner == nil else { return nil }
        let lease = UUID()
        owner = lease
        return lease
    }

    func beginRead() async -> UUID {
        while true {
            if let lease = begin() { return lease }
            await withCheckedContinuation { readers.append($0) }
        }
    }

    func end(_ lease: UUID) {
        guard owner == lease else { return }
        owner = nil
        let waiting = readers
        readers.removeAll()
        for reader in waiting { reader.resume() }
    }
}

@MainActor
final class FilterClient: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    // Keep the site controller alive when the sheet closes. Process holds
    // remain tied to the separate, short-lived process panel connection.
    enum Scope { case sites, process }
    static let siteSession = FilterClient(.sites)
    private let scope: Scope
    @Published private(set) var sites = SiteFirewall()
    @Published private(set) var siteSubject: FilterSubject?
    @Published private(set) var siteSubjects: [FilterSubject] = []
    @Published private(set) var accountActive = false
    @Published private(set) var subjectAvailable = true
    enum Setup: String {
        case unknown = "Not checked"
        case missing = "Setup needed"
        case disabled = "Disabled"
        case enabled = "Enabled in macOS"
        case incompatible = "Configuration conflict"
        case unavailable = "Status unavailable"
    }

    @Published private(set) var setup = Setup.unknown
    @Published var status = "No provider connection confirmed."
    @Published var receipts: [FilterReceipt] = []
    @Published var pending = false
    @Published var connected = false
    @Published var refusal: String?
    private var connection: NSXPCConnection?
    private var request: OSSystemExtensionRequest?
    private var sequence = 0
    private var updatingPreferences = false
    private var activationLease: UUID?
    private let preferences: FilterPreferences?
    private let coordinator = FilterPreferenceCoordinator.shared

    init(_ scope: Scope, preferences: FilterPreferences? = nil) {
        self.preferences = preferences
        self.scope = scope
        super.init()
    }

    // A saved preference is not a provider receipt. This inspection must never
    // install, authorize, enable, or connect to anything.
    func inspect(_ override: FilterPreferences? = nil) async {
        guard !connected, !pending else { return }
        pending = true
        status = "Reading filter configuration…"
        let current = sequence
        let lease = await coordinator.beginRead()
        defer {
            coordinator.end(lease)
            if current == sequence { pending = false }
        }
        guard current == sequence else { return }
        let manager = override ?? preferences ?? NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
            guard current == sequence else { return }
            guard let match = manager.providerConfiguration else {
                setup = .missing
                status = "Enable the filter and approve PortPilot in macOS to apply rules to your apps."
                return
            }
            guard match.filterDataProviderBundleIdentifier == FilterIdentity.provider, match.filterSockets else {
                setup = .incompatible
                status = "The saved filter has a different provider or no socket coverage. Review it in System Settings."
                return
            }
            setup = manager.isEnabled ? .enabled : .disabled
            status = manager.isEnabled
                ? "Connect to the provider to check and manage rules."
                : "Enable the filter to check new connections from your apps."
        } catch {
            guard current == sequence else { return }
            setup = .unavailable
            status = Self.diagnostic(error, action: "read the filter settings")
        }
    }

    static func diagnostic(_ error: Error, action: String) -> String {
        let detail = error as NSError
        let cause: String
        if detail.domain == OSSystemExtensionErrorDomain {
            // OSSystemExtensionErrorCode values from SystemExtensions.h.
            switch detail.code {
            case 2: cause = "This build lacks a required entitlement. Use a correctly provisioned build."
            case 3: cause = "Open PortPilot from Applications and try again."
            case 4...7: cause = "macOS couldn’t identify the embedded filter. Check the installed app bundle."
            case 8, 9: cause = "macOS rejected the extension. Check signing, provisioning and notarization."
            case 10: cause = "System policy forbids this extension. Contact your Mac administrator."
            case 11, 12: cause = "The request was cancelled or replaced. Check the filter status before retrying."
            case 13: cause = "Approve PortPilot in System Settings, then retry."
            default: cause = detail.localizedDescription
            }
        } else {
            cause = detail.localizedDescription
        }
        return "Couldn’t \(action). \(cause) (\(detail.domain) \(detail.code))"
    }

    func activate() {
        guard !pending, !connected, setup != .incompatible else { return }
        guard FilterIdentity.team != nil else {
            status = "This build needs a signed and provisioned system extension."
            return
        }
        guard let lease = beginConfiguration() else { return }
        activationLease = lease
        let activation = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: FilterIdentity.provider, queue: .main)
        activation.delegate = self
        request = activation
        pending = true
        status = "Requesting extension activation…"
        OSSystemExtensionManager.shared.submitRequest(activation)
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        ext.bundleVersion.compare(existing.bundleVersion, options: .numeric) == .orderedAscending ? .cancel : .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            guard self.request === request else { return }
            status = "Waiting for approval. In System Settings, find Network Extensions and allow PortPilot. Then review the filter prompt."
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            guard self.request === request else { return }
            self.request = nil
            guard let lease = self.activationLease else { return }
            self.activationLease = nil
            if result == .completed {
                configure(enable: true, manager: preferences ?? NEFilterManager.shared(), lease: lease)
            } else {
                coordinator.end(lease)
                pending = false
                status = "Restart macOS to finish activation, then enable the filter."
            }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.request === request else { return }
            self.request = nil
            endActivation()
            pending = false
            status = Self.diagnostic(error, action: "activate the extension")
        }
    }

    private func beginConfiguration() -> UUID? {
        guard let lease = coordinator.begin() else {
            status = "Another filter settings operation is in progress. Try again when it finishes."
            return nil
        }
        return lease
    }

    private func endActivation() {
        if let activationLease { coordinator.end(activationLease) }
        activationLease = nil
    }

    func configure(enable: Bool, manager: FilterPreferences? = nil) {
        guard !pending, let lease = beginConfiguration() else { return }
        configure(enable: enable, manager: manager ?? preferences ?? NEFilterManager.shared(), lease: lease)
    }

    private func configure(enable: Bool, manager: FilterPreferences, lease: UUID) {
        updatingPreferences = true
        pending = true
        status = enable ? "Enabling filter…" : "Disabling filter…"
        let current = sequence
        Task {
            defer {
                coordinator.end(lease)
                if current == sequence {
                    updatingPreferences = false
                    pending = false
                }
            }
            do {
                try await manager.loadFromPreferences()
                guard current == sequence else { return }
                if let config = manager.providerConfiguration {
                    guard config.filterDataProviderBundleIdentifier == FilterIdentity.provider else {
                        status = "A different filter configuration was found. No changes made."
                        return
                    }
                    guard !enable || config.filterSockets else {
                        status = "The saved filter doesn’t cover sockets. No changes made."
                        return
                    }
                } else if enable {
                    let config = NEFilterProviderConfiguration()
                    config.filterSockets = true
                    config.filterDataProviderBundleIdentifier = FilterIdentity.provider
                    manager.providerConfiguration = config
                    manager.localizedDescription = "PortPilot network policies"
                } else {
                    disconnect("No filter configuration found.")
                    return
                }
                manager.isEnabled = enable
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
                guard current == sequence else { return }
                guard manager.isEnabled == enable, let saved = manager.providerConfiguration,
                      saved.filterDataProviderBundleIdentifier == FilterIdentity.provider,
                      !enable || saved.filterSockets else {
                    setup = .unavailable
                    status = "macOS hasn’t confirmed this change. Check the filter in System Settings."
                    return
                }
                updatingPreferences = false
                pending = false
                setup = enable ? .enabled : .disabled
                if enable {
                    connect()
                } else {
                    Self.siteSession.setup = .disabled
                    Self.siteSession.disconnect("Filter disabled. Site controller disconnected.")
                    disconnect("Filter disabled. The extension remains installed.")
                }
            } catch {
                if current == sequence {
                    setup = .unavailable
                    status = Self.diagnostic(error, action: enable ? "enable the filter" : "disable the filter")
                }
            }
        }
    }

    #if SWIFT_PACKAGE
    // Compiled exclusively in the macOS test target. The app always requires the signed provider.
    @discardableResult func connect(to endpoint: NSXPCListenerEndpoint) -> NSXPCConnection? {
        guard connection == nil, !pending else { return nil }
        let channel = NSXPCConnection(listenerEndpoint: endpoint)
        start(channel)
        return channel
    }
    #endif

    func connect() {
        guard connection == nil, !pending else { return }
        guard let service = FilterIdentity.service else { status = "This build has no signing team."; return }
        let channel = NSXPCConnection(machServiceName: service, options: .privileged)
        guard FilterIdentity.require(FilterIdentity.provider, on: channel) else {
            status = "Couldn’t verify the provider identity. Check the signed app."
            return
        }
        status = "Waiting for a reply from the provider…"
        start(channel)
    }

    private func start(_ channel: NSXPCConnection) {
        channel.remoteObjectInterface = NSXPCInterface(with: FilterBridge.self)
        let lost: () -> Void = { [weak self, weak channel] in
            Task { @MainActor in
                guard let self, let channel, self.connection === channel else { return }
                // Disabling can stop the provider before the preferences save completes.
                // Clear stale receipts immediately, but let the readback decide the result.
                if self.updatingPreferences {
                    self.clearChannel()
                    return
                }
                self.providerUnavailable("Provider offline. No confirmed rules.")
            }
        }
        channel.invalidationHandler = lost
        channel.interruptionHandler = lost
        connection = channel
        channel.resume()
        send()
    }

    func selectSiteTarget(_ subject: FilterSubject?) {
        guard connected, !pending else { return }
        siteSubject = subject
        sites = SiteFirewall()
        refusal = nil
        subjectAvailable = true
        send()
    }

    func send(_ command: FilterCommand? = nil, site: SiteFirewall.Change? = nil) {
        guard let channel = connection, !pending else { return }
        if let command, command.rule != .allow, !command.subject.matches(uid: getuid()) {
            refusal = "Process changed or unavailable. Refresh the snapshot."
            return
        }
        sequence += 1
        let current = sequence
        pending = true
        let complete: (Data?) -> Void = { [weak self] data in
            Task { @MainActor in
                guard let self, current == self.sequence, self.pending else { return }
                self.pending = false
                guard let data, let result = try? JSONDecoder().decode(FilterReply.self, from: data) else {
                    self.providerUnavailable("No confirmation from the provider. Check filter status, version and permissions.")
                    return
                }
                if self.scope == .sites {
                    guard let sites = result.sites, let subjects = result.siteSubjects, let account = result.accountActive else {
                        self.disconnect("Site rules weren't confirmed. Check the installed filter version.")
                        return
                    }
                    self.sites = sites
                    self.siteSubjects = subjects
                    self.accountActive = account
                    if site != nil {
                        self.refusal = result.accepted ? nil : "Change refused. Check the running process, rules and scope limits."
                    } else {
                        self.subjectAvailable = result.accepted
                    }
                    self.status = "Provider connected · Account rules \(account ? "active" : "off") · \(subjects.count) process lists"
                } else {
                    if command != nil {
                        self.refusal = result.accepted ? nil : "Rule refused. Check process ownership, scope and the 64-rule limit."
                    }
                    self.receipts = result.rules
                    self.status = "Connected · \(result.rules.count) rules confirmed"
                }
                self.connected = true
            }
        }
        guard let remote = channel.remoteObjectProxyWithErrorHandler({ _ in complete(nil) }) as? FilterBridge else {
            complete(nil)
            return
        }
        do {
            if scope == .sites {
                let request = SiteFilterRequest(version: 2, subject: siteSubject, change: site)
                remote.updateSites(try JSONEncoder().encode(request), reply: complete)
            } else {
                remote.update(try command.map { try JSONEncoder().encode($0) }, reply: complete)
            }
        } catch { complete(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { complete(nil) }
    }

    private func providerUnavailable(_ reason: String) {
        disconnect(reason)
        setup = .unknown
        let current = sequence
        Task {
            guard current == sequence else { return }
            await inspect()
            guard current == sequence, !connected else { return }
            status = reason + " " + status
        }
    }

    func disconnect(_ reason: String) {
        endActivation()
        sequence += 1
        request?.delegate = nil
        request = nil
        updatingPreferences = false
        pending = false
        clearChannel()
        status = reason
    }

    private func clearChannel() {
        let old = connection
        connection = nil
        old?.invalidate()
        receipts = []
        sites = SiteFirewall()
        siteSubject = nil
        siteSubjects = []
        accountActive = false
        subjectAvailable = true
        refusal = nil
        connected = false
    }
}

// The provider returns account policy and every active process list alongside
// the selected target's decision history. Only that history is target-specific.
extension FilterClient {
    var overviewStatus: String {
        guard connected else { return "Site rules unavailable" }
        if siteSubjects.isEmpty {
            return accountActive ? "Account rules active" : "Connected · no site rules"
        }
        let processes = siteSubjects.count == 1 ? "1 process" : "\(siteSubjects.count) processes"
        return accountActive ? "Account + \(processes)" : "Rules for \(processes)"
    }

    var overviewTarget: String {
        siteSubject.map { "Mac · PID \($0.pid)" } ?? "Mac · account"
    }

    func refreshOverview() {
        // Never open a provider session or replace an in-flight command.
        guard scope == .sites, connected, !pending else { return }
        send()
    }
}
