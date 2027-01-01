import SystemExtensions
import Foundation
import NetworkExtension
import XCTest
@testable import PortManagerLib

/// Only the test process can reach this anonymous listener. No Mach service,
/// extension launch, code identity check, filter settings or real socket filtering.
private final class Fixture: NSObject, NSXPCListenerDelegate {
    private let listener = NSXPCListener.anonymous()
    var endpoint: NSXPCListenerEndpoint { listener.endpoint }
    private var clients: [NSXPCConnection] = []
    let session: FilterSession<Int>

    init(resume: @escaping (Int, ProcessRule) -> Void = { _, _ in XCTFail("Unexpected resume") }) {
        session = FilterSession(resume: resume)
        super.init()
        listener.delegate = self
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.processIdentifier == getpid() else { return false }
        return session.attach(connection)
    }

    func connect() -> NSXPCConnection {
        let client = NSXPCConnection(listenerEndpoint: listener.endpoint)
        client.remoteObjectInterface = NSXPCInterface(with: FilterBridge.self)
        client.resume()
        clients.append(client)
        return client
    }

    func stop() {
        session.stop()
        clients.forEach { $0.invalidate() }
        listener.invalidate()
    }

    func decide(_ flow: Int, name: String? = nil, pid: Int = Int(getpid()), uid: uid_t = getuid(),
                port: Int? = 443, endpointName: String? = nil) -> ProcessRule {
        session.decide(flow, uid: uid, pid: pid) {
            .init(address: "127.0.0.1", port: port, hostname: name, endpointName: endpointName)
        }
    }
}

private extension NSXPCConnection {
    // A nil provider response is meaningful. Never treat a lost connection or timeout as a refusal.
    func sendRequest(_ data: Data?, sites: Bool = false) throws -> FilterReply? {
        let done = DispatchSemaphore(value: 0)
        var response: Data?
        var failure: Error?
        let proxy = try XCTUnwrap(remoteObjectProxyWithErrorHandler { error in
            failure = error
            done.signal()
        } as? FilterBridge)
        let receive: (Data?) -> Void = { response = $0; done.signal() }
        if sites { proxy.updateSites(data, reply: receive) }
        else { proxy.update(data, reply: receive) }
        guard done.wait(timeout: .now() + 4) == .success else { throw CocoaError(.xpcConnectionInterrupted) }
        if let failure { throw failure }
        return try response.map { try JSONDecoder().decode(FilterReply.self, from: $0) }
    }

    func process(_ command: FilterCommand? = nil) throws -> FilterReply {
        try XCTUnwrap(sendRequest(command.map { try JSONEncoder().encode($0) }))
    }

    func site(_ change: SiteFirewall.Change? = nil, subject: FilterSubject? = nil) throws -> FilterReply {
        let request = SiteFilterRequest(version: 2, subject: subject, change: change)
        return try XCTUnwrap(sendRequest(JSONEncoder().encode(request), sites: true))
    }
}

private final class FixturePreferences: FilterPreferences {
    var localizedDescription: String?
    var isEnabled = true
    var providerConfiguration: NEFilterProviderConfiguration? = NEFilterProviderConfiguration()
    var loads = 0
    var saves = 0
    var onSave: (@MainActor () async throws -> Void)?

    init() {
        providerConfiguration?.filterDataProviderBundleIdentifier = FilterIdentity.provider
        providerConfiguration?.filterSockets = true
    }

    func loadFromPreferences() async throws { loads += 1 }
    func saveToPreferences() async throws {
        saves += 1
        try await onSave?()
    }
}

final class FilterSessionTests: XCTestCase {
    @MainActor private func settle(_ client: FilterClient, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while client.pending && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(client.pending, "No reply", file: file, line: line)
    }

    @MainActor func testFilterInspectionDistinguishesApprovalFromLiveReceiptsWithoutSaving() async {
        let client = FilterClient(.sites)
        let preferences = FixturePreferences()
        await client.inspect(preferences)
        XCTAssertEqual(client.setup, .enabled)
        XCTAssertFalse(client.connected)
        XCTAssertFalse(client.pending)
        preferences.isEnabled = false
        await client.inspect(preferences)
        XCTAssertEqual(client.setup, .disabled)
        preferences.providerConfiguration?.filterSockets = false
        await client.inspect(preferences)
        XCTAssertEqual(client.setup, .incompatible)
        preferences.providerConfiguration = nil
        await client.inspect(preferences)
        XCTAssertEqual(client.setup, .missing)
        XCTAssertEqual(preferences.saves, 0)
        XCTAssertEqual(preferences.loads, 4)
    }

    @MainActor func testActivationErrorsIncludeFailureStageAndSystemCode() {
        let error = NSError(domain: OSSystemExtensionErrorDomain, code: 9)
        let message = FilterClient.diagnostic(error, action: "activate the extension")
        XCTAssertTrue(message.contains("activate the extension"))
        XCTAssertTrue(message.contains("notarization"))
        XCTAssertTrue(message.contains("9"))
    }

    @MainActor func testHostReadsHoldsDropsAndReleaseFromProvider() async throws {
        let dropped = expectation(description: "blocking a paused rule drops its held flow")
        let fixture = Fixture { flow, rule in
            XCTAssertEqual(flow, 2)
            XCTAssertEqual(rule, .block)
            dropped.fulfill()
        }
        let client = FilterClient(.process)
        defer { client.disconnect("Done"); fixture.stop() }
        let me = try subject()
        let scope = DestinationScope(network: "127.0.0.1", port: 443)
        client.connect(to: fixture.endpoint)
        XCTAssertFalse(client.connected)
        try await settle(client)
        XCTAssertTrue(client.connected)
        client.send(.init(subject: me, rule: .pause, scope: scope))
        try await settle(client)
        XCTAssertEqual(fixture.decide(1, port: 80), .allow)
        XCTAssertEqual(fixture.decide(2), .pause)
        client.send()
        try await settle(client)
        XCTAssertEqual(client.receipts.first?.held, 1)
        client.send(.init(subject: me, rule: .block))
        try await settle(client)
        XCTAssertNotNil(client.refusal)
        XCTAssertEqual(client.receipts.first?.rule, .pause)
        client.send(.init(subject: me, rule: .block, scope: scope))
        try await settle(client)
        await fulfillment(of: [dropped], timeout: 3)
        XCTAssertNil(client.refusal)
        XCTAssertEqual(fixture.decide(3), .block)
        client.send()
        try await settle(client)
        XCTAssertEqual(client.receipts.first?.dropped, 2)
        client.send(.init(subject: me, rule: .allow))
        try await settle(client)
        XCTAssertTrue(client.receipts.isEmpty)
        XCTAssertEqual(fixture.decide(4), .allow)
    }

    @MainActor func testHostChangesSiteTargetsAndDiscardsStateOnProviderStop() async throws {
        let fixture = Fixture()
        let client = FilterClient(.sites, preferences: FixturePreferences())
        defer { client.disconnect("Done"); fixture.stop() }
        let me = try subject()
        client.connect(to: fixture.endpoint)
        try await settle(client)
        client.send(site: .block(host: "one.test", subdomains: false))
        try await settle(client)
        XCTAssertTrue(client.accountActive)
        client.selectSiteTarget(me)
        try await settle(client)
        XCTAssertTrue(client.sites.rules.isEmpty)
        client.send(site: .block(host: "two.test", subdomains: false))
        try await settle(client)
        XCTAssertEqual(client.siteSubjects, [me])
        XCTAssertEqual(fixture.decide(1, name: "one.test"), .block)
        XCTAssertEqual(fixture.decide(2, name: "two.test"), .block)
        client.selectSiteTarget(nil)
        try await settle(client)
        XCTAssertEqual(client.sites.rules.map(\.host), ["one.test"])
        client.send(site: .permit(host: "one.test", minutes: 5))
        try await settle(client)
        XCTAssertEqual(fixture.decide(3, name: "one.test"), .allow)
        client.send(site: .revoke(host: "one.test"))
        try await settle(client)
        XCTAssertEqual(fixture.decide(4, name: "one.test"), .block)
        client.selectSiteTarget(.init(pid: me.pid, token: "expired"))
        try await settle(client)
        XCTAssertFalse(client.subjectAvailable)
        XCTAssertTrue(client.sites.rules.isEmpty)
        XCTAssertTrue(client.accountActive)
        client.selectSiteTarget(me)
        try await settle(client)
        XCTAssertEqual(client.sites.rules.map(\.host), ["two.test"])
        fixture.session.stop()
        client.send()
        try await settle(client)
        XCTAssertFalse(client.connected)
        XCTAssertTrue(client.sites.rules.isEmpty)
        XCTAssertTrue(client.siteSubjects.isEmpty)
        XCTAssertNil(client.siteSubject)
        XCTAssertFalse(client.accountActive)
    }

    @MainActor func testProviderLossReloadsCurrentPreferencesWithoutSaving() async throws {
        for enabled in [false, true] {
            let preferences = FixturePreferences()
            let client = FilterClient(.sites, preferences: preferences)
            let fixture = Fixture()
            defer { client.disconnect("Done"); fixture.stop() }
            await client.inspect()
            XCTAssertEqual(client.setup, .enabled)
            let channel = try XCTUnwrap(client.connect(to: fixture.endpoint))
            try await settle(client)
            XCTAssertTrue(client.connected)
            preferences.isEnabled = enabled
            channel.invalidate()
            let deadline = ContinuousClock.now + .seconds(3)
            while (client.connected || client.pending || preferences.loads < 2) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(client.connected)
            XCTAssertEqual(preferences.loads, 2)
            XCTAssertEqual(client.setup, enabled ? .enabled : .disabled)
            XCTAssertEqual(preferences.saves, 0)
        }
    }

    @MainActor func testOtherPanelCannotMutateDuringAnInFlightPreferencesSave() async throws {
        let preferences = FixturePreferences()
        let process = FilterClient(.process, preferences: preferences)
        let sites = FilterClient(.sites, preferences: preferences)
        preferences.onSave = {
            // Closing a panel cannot cancel a save already submitted to macOS.
            process.disconnect("Closed")
            sites.configure(enable: true)
            XCTAssertTrue(sites.status.contains("operation is in progress"))
            XCTAssertFalse(sites.pending)
        }
        process.configure(enable: false)
        let deadline = ContinuousClock.now + .seconds(3)
        while preferences.loads < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        preferences.onSave = nil
        XCTAssertEqual(preferences.loads, 2)
        XCTAssertEqual(preferences.saves, 1)
        XCTAssertFalse(preferences.isEnabled)
        await sites.inspect()
        XCTAssertEqual(sites.setup, .disabled)
    }

    @MainActor func testDisableReadsBackPreferencesEvenIfProviderDisconnectsDuringSave() async throws {
        let fixture = Fixture()
        let client = FilterClient(.process)
        defer { client.disconnect("Done"); fixture.stop() }
        let channel = try XCTUnwrap(client.connect(to: fixture.endpoint))
        try await settle(client)
        XCTAssertTrue(client.connected)
        let preferences = FixturePreferences()
        preferences.onSave = {
            channel.invalidate()
            let deadline = ContinuousClock.now + .seconds(2)
            while client.connected && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(client.connected)
            XCTAssertTrue(client.pending)
        }
        client.configure(enable: false, manager: preferences)
        try await settle(client)
        XCTAssertEqual(preferences.saves, 1)
        XCTAssertEqual(preferences.loads, 2)
        XCTAssertFalse(preferences.isEnabled)
        XCTAssertTrue(client.status.hasPrefix("Filter disabled"))
    }

    @MainActor func testDisableDoesNotClaimSuccessIfReloadedProviderChanged() async throws {
        let client = FilterClient(.process)
        let preferences = FixturePreferences()
        preferences.onSave = { [weak preferences] in
            preferences?.providerConfiguration?.filterDataProviderBundleIdentifier = "different.test"
        }
        client.configure(enable: false, manager: preferences)
        try await settle(client)
        XCTAssertEqual(preferences.loads, 2)
        XCTAssertFalse(client.status.hasPrefix("Filter disabled"))
        client.configure(enable: false, manager: preferences)
        try await settle(client)
        XCTAssertEqual(preferences.saves, 1)
    }

    @MainActor func testSocketCoverageMustBePresentBeforeAndAfterSaving() async throws {
        let client = FilterClient(.process)
        let preferences = FixturePreferences()
        preferences.providerConfiguration?.filterSockets = false
        client.configure(enable: true, manager: preferences)
        try await settle(client)
        XCTAssertEqual(preferences.saves, 0)
        XCTAssertFalse(client.connected)
        preferences.providerConfiguration?.filterSockets = true
        preferences.onSave = { [weak preferences] in preferences?.providerConfiguration?.filterSockets = false }
        client.configure(enable: true, manager: preferences)
        try await settle(client)
        XCTAssertEqual(preferences.saves, 1)
        XCTAssertEqual(preferences.loads, 3)
        XCTAssertFalse(client.connected)
        XCTAssertTrue(client.status.contains("hasn’t confirmed"))
    }

    @MainActor func testClosingPanelCancelsPreferenceChangeBeforeInitialReadFinishes() async throws {
        let client = FilterClient(.process)
        let preferences = FixturePreferences()
        client.configure(enable: false, manager: preferences)
        client.disconnect("Closed")
        let deadline = ContinuousClock.now + .seconds(2)
        while preferences.loads == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(client.pending)
        XCTAssertEqual(client.status, "Closed")
        XCTAssertEqual(preferences.saves, 0)
        XCTAssertTrue(preferences.isEnabled)
    }

    private func subject(_ pid: Int = Int(getpid())) throws -> FilterSubject {
        let start = try XCTUnwrap(PortManager().processIncarnationToken(pid: pid))
        return FilterSubject(pid: pid, token: start)
    }

    func testInvalidRequestsCannotOccupyAControllerOrReadAnotherClientsPolicy() throws {
        let fixture = Fixture()
        defer { fixture.stop() }
        let rejected = fixture.connect(), process = fixture.connect(), sites = fixture.connect()
        XCTAssertNil(try rejected.sendRequest(Data([0])))
        XCTAssertNil(try rejected.sendRequest(Data(repeating: 65, count: 1025)))
        let stale = FilterSubject(pid: Int(getpid()), token: "old")
        XCTAssertFalse(try rejected.process(.init(subject: stale, rule: .block)).accepted)
        XCTAssertTrue(try process.process().accepted)
        XCTAssertNil(try rejected.sendRequest(nil))
        let request = SiteFilterRequest(version: 2, subject: nil, change: .block(host: "one.test", subdomains: false))
        let bytes = try JSONEncoder().encode(request)
        XCTAssertNil(try process.sendRequest(bytes, sites: true))
        let wrongVersion = SiteFilterRequest(version: 1, subject: nil, change: request.change)
        XCTAssertNil(try rejected.sendRequest(JSONEncoder().encode(wrongVersion), sites: true))
        XCTAssertNil(try rejected.sendRequest(Data(repeating: 65, count: 32769), sites: true))
        XCTAssertTrue(try sites.site(request.change).accepted)
        XCTAssertNil(try rejected.sendRequest(bytes, sites: true))
        XCTAssertEqual(fixture.decide(1, name: "one.test"), .block)
    }

    func testAccountThenProcessThenDestinationAndDisconnect() throws {
        let resumed = expectation(description: "process disconnect releases held flow")
        let fixture = Fixture { flow, rule in
            XCTAssertEqual(flow, 4)
            XCTAssertEqual(rule, .allow)
            resumed.fulfill()
        }
        defer { fixture.stop() }
        let sites = fixture.connect(), process = fixture.connect(), me = try subject()
        let name = "blocked.test"
        XCTAssertTrue(try sites.site(.block(host: name, subdomains: false)).accepted)
        XCTAssertTrue(try sites.site(.allow(host: name, subdomains: false), subject: me).accepted)
        let pause = FilterCommand(subject: me, rule: .pause, scope: .init(network: "127.0.0.1", port: 443))
        XCTAssertTrue(try process.process(pause).accepted)
        XCTAssertEqual(fixture.decide(1, name: name), .block)
        XCTAssertEqual(fixture.decide(2, name: "other.test"), .block)
        XCTAssertEqual(fixture.decide(3, name: name, uid: getuid() + 1), .allow)
        XCTAssertEqual(try process.process().rules.first?.held, 0)
        XCTAssertTrue(try sites.site(.permit(host: name, minutes: 5)).accepted)
        XCTAssertEqual(fixture.decide(4, name: name), .pause)
        XCTAssertEqual(fixture.decide(5, name: name, port: nil), .allow)
        XCTAssertEqual(try process.process().rules.first?.held, 1)
        XCTAssertTrue(try sites.site(.revoke(host: name)).accepted)
        process.invalidate()
        wait(for: [resumed], timeout: 4)
        XCTAssertEqual(fixture.decide(6, endpointName: name), .block)
        XCTAssertEqual(fixture.decide(7), .allow)
        XCTAssertEqual(try sites.site().sites?.unnamed, 1)
        XCTAssertEqual(try fixture.connect().process().rules.count, 0)
        sites.invalidate()
        let deadline = Date().addingTimeInterval(3)
        while fixture.decide(8, name: name) != .allow && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertEqual(fixture.decide(9, name: name), .allow)
        XCTAssertEqual(fixture.decide(10, name: "other.test"), .allow)
    }

    func testStopIsFinalEvenForIdlePeersAndHeldFlowsFinishOnlyOnce() throws {
        let resumed = expectation(description: "held flows resolved exactly once")
        resumed.expectedFulfillmentCount = 2
        resumed.assertForOverFulfill = true
        let fixture = Fixture { flow, rule in
            XCTAssertTrue([1, 2].contains(flow))
            XCTAssertEqual(rule, flow == 1 ? .block : .allow)
            resumed.fulfill()
        }
        defer { fixture.stop() }
        let idle = fixture.connect(), active = fixture.connect(), me = try subject()
        XCTAssertFalse(try XCTUnwrap(idle.site().accountActive))
        XCTAssertTrue(try active.process(.init(subject: me, rule: .pause)).accepted)
        XCTAssertEqual(fixture.decide(1), .pause)
        XCTAssertEqual(try active.process(.init(subject: me, rule: .block)).rules.first?.dropped, 1)
        XCTAssertEqual(try active.process(.init(subject: me, rule: .allow)).rules.count, 0)
        XCTAssertTrue(try active.process(.init(subject: me, rule: .pause)).accepted)
        XCTAssertEqual(fixture.decide(2), .pause)
        fixture.session.stop()
        fixture.session.stop()
        wait(for: [resumed], timeout: 4)
        let request = SiteFilterRequest(version: 2, subject: nil, change: .block(host: "stop.test", subdomains: false))
        XCTAssertNil(try idle.sendRequest(JSONEncoder().encode(request), sites: true))
        XCTAssertNil(try active.sendRequest(nil))
        XCTAssertEqual(fixture.decide(3, name: "stop.test"), .allow)
        let next = Fixture()
        defer { next.stop() }
        XCTAssertEqual(try next.connect().process().rules.count, 0)
        XCTAssertEqual(next.decide(4, name: "stop.test"), .allow)
    }

    func testFullSizePolicyAndDecisionReceiptsUseTheRealBridge() throws {
        let fixture = Fixture()
        defer { fixture.stop() }
        let client = fixture.connect(), me = try subject()
        let label = String(repeating: "a", count: 60)
        let rules = (0..<64).map {
            SitePolicy.Rule(host: "host\($0).\(label).\(label).\(label).\(label)", subdomains: false)
        }
        let policy = SitePolicy(mode: .block, rules: rules)
        XCTAssertTrue(try client.site(.replace(policy), subject: me).accepted)
        XCTAssertTrue(try client.site(.recordDecisions(true), subject: me).accepted)
        for (index, rule) in rules.enumerated() {
            XCTAssertEqual(fixture.decide(index, name: rule.host), .block)
        }
        let receipt = try client.site(subject: me)
        XCTAssertEqual(receipt.siteSubjects, [me])
        XCTAssertEqual(receipt.sites?.rules.count, 64)
        XCTAssertEqual(receipt.sites?.blocked, 64)
        XCTAssertEqual(receipt.sites?.history.count, 64)
    }

    func testProcessExitReleasesHoldAndExpiresOnlyItsSiteList() throws {
        let resumed = expectation(description: "expired process hold resumed")
        let fixture = Fixture { flow, rule in
            XCTAssertEqual(flow, 1)
            XCTAssertEqual(rule, .allow)
            resumed.fulfill()
        }
        defer { fixture.stop() }
        let child = Process(), input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        let other = try subject(Int(child.processIdentifier))
        let process = fixture.connect(), sites = fixture.connect()
        XCTAssertTrue(try sites.site(.block(host: "account.test", subdomains: false)).accepted)
        XCTAssertTrue(try sites.site(.block(host: "child.test", subdomains: false), subject: other).accepted)
        XCTAssertTrue(try process.process(.init(subject: other, rule: .pause)).accepted)
        XCTAssertEqual(fixture.decide(1, pid: other.pid), .pause)
        XCTAssertEqual(fixture.decide(2, name: "child.test", pid: other.pid), .block)
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        fixture.session.expire()
        wait(for: [resumed], timeout: 4)
        XCTAssertTrue(try process.process().rules.isEmpty)
        XCTAssertEqual(try sites.site().siteSubjects, [])
        XCTAssertFalse(try sites.site(.clear, subject: other).accepted)
        XCTAssertEqual(fixture.decide(3, name: "child.test", pid: other.pid), .allow)
        XCTAssertEqual(fixture.decide(4, name: "account.test"), .block)
    }
}

extension FilterSessionTests {
    @MainActor func testOverviewUsesAllPolicyScopesAndRefreshesOnlySelectedReceipts() async throws {
        let fixture = Fixture()
        let client = FilterClient(.sites, preferences: FixturePreferences())
        defer { client.disconnect("Done"); fixture.stop() }
        client.refreshOverview()
        XCTAssertFalse(client.pending)
        XCTAssertEqual(client.overviewStatus, "Site rules unavailable")
        let me = try subject()
        client.connect(to: fixture.endpoint)
        try await settle(client)
        XCTAssertEqual(client.overviewStatus, "Connected · no site rules")
        client.send(site: .block(host: "one.test", subdomains: false))
        try await settle(client)
        client.selectSiteTarget(me)
        try await settle(client)
        XCTAssertFalse(client.sites.active)
        XCTAssertEqual(client.overviewStatus, "Account rules active")
        XCTAssertEqual(client.overviewTarget, "Mac · PID \(me.pid)")
        client.send(site: .block(host: "two.test", subdomains: false))
        try await settle(client)
        XCTAssertEqual(client.overviewStatus, "Account + 1 process")
        client.selectSiteTarget(nil)
        try await settle(client)
        client.send(site: .clear)
        try await settle(client)
        XCTAssertEqual(client.overviewTarget, "Mac · account")
        XCTAssertEqual(client.overviewStatus, "Rules for 1 process")
        client.selectSiteTarget(me)
        try await settle(client)
        client.send(site: .recordDecisions(true))
        try await settle(client)
        for flow in 1...2 {
            XCTAssertEqual(fixture.decide(flow, name: "two.test"), .block)
            client.refreshOverview()
            try await settle(client)
            XCTAssertEqual(client.sites.history.count, flow)
            XCTAssertEqual(client.siteSubject, me)
        }
    }
}
