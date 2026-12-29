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
    @Published var status = "Connect to an enabled filter, or request macOS approval."
    @Published var receipts: [FilterReceipt] = []
    @Published var pending = false
    @Published var connected = false
    @Published var refusal: String?
    private var connection: NSXPCConnection?
    private var request: OSSystemExtensionRequest?
    private var sequence = 0
    private var updatingPreferences = false

    init(_ scope: Scope) {
        self.scope = scope
        super.init()
    }

    func activate() {
        guard FilterIdentity.team != nil else {
            status = "This build needs a signed and provisioned system extension."
            return
        }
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
            status = "Approve PortPilot in System Settings to continue."
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            guard self.request === request else { return }
            self.request = nil
            if result == .completed { configure(enable: true) }
            else { pending = false; status = "Restart macOS to finish activation, then enable the filter." }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.request === request else { return }
            self.request = nil
            pending = false
            status = error.localizedDescription
        }
    }

    func configure(enable: Bool, manager: FilterPreferences = NEFilterManager.shared()) {
        guard !updatingPreferences else { return }
        updatingPreferences = true
        pending = true
        status = enable ? "Enabling filter…" : "Disabling filter…"
        let current = sequence
        Task {
            defer {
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
                    status = "macOS hasn’t confirmed this change. Check the filter in System Settings."
                    return
                }
                updatingPreferences = false
                pending = false
                if enable {
                    connect()
                } else {
                    Self.siteSession.disconnect("Filter disabled. Site controller disconnected.")
                    disconnect("Filter disabled. The extension remains installed.")
                }
            } catch {
                if current == sequence { status = error.localizedDescription }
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
        guard FilterIdentity.require(FilterIdentity.provider, on: channel) else { return }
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
                self.disconnect("Provider offline. No confirmed rules. Check filter approval and reconnect.")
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
                    self.disconnect("No confirmation from the provider. Check filter status, version and permissions.")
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
                    self.status = "Connected · Account \(account ? "on" : "off") · \(subjects.count) process lists"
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

    func disconnect(_ reason: String) {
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
