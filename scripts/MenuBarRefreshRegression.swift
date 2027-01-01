// Compiled with the production controller in one file by test_menubar_refresh.py.
// Private probes stay out of the shipped app; discovery and UI are production code.
import CoreLocation
import Darwin

extension MenuBarController {
    var regressionTitle: String { statusItem?.button?.title ?? "missing" }
    var regressionInterval: TimeInterval { portRefreshTimer?.timeInterval ?? -1 }
    var regressionPanelVisible: Bool { panel?.isVisible ?? false }
    var regressionTooltip: String { statusItem?.button?.toolTip ?? "" }
    func regressionDismiss() { dismissPanel() }
    func regressionResetGlance() { glanceResetDate = Date(); refreshCapsuleMetrics() }
}

private final class LoopbackFixture {
    let fd: Int32
    let port: Int
    private var closed = false

    init(datagram: Bool = false) throws {
        let descriptor = socket(AF_INET, datagram ? SOCK_DGRAM : SOCK_STREAM, 0)
        fd = descriptor
        guard descriptor >= 0 else { throw Failure("socket") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, datagram || listen(descriptor, 1) == 0 else {
            Darwin.close(descriptor); throw Failure("bind/listen")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard named == 0 else { Darwin.close(descriptor); throw Failure("getsockname") }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    func matches(_ row: PortProcess, protocolName: String = "tcp") -> Bool {
        row.pid == Int(getpid()) && row.port == port && row.protocolName == protocolName
    }

    func close() { if !closed { closed = true; Darwin.close(fd) } }
    deinit { close() }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
@MainActor
private enum MenuBarRefreshRegression {
    private static var passed = 0

    static func check(_ condition: @autoclosure () -> Bool, _ name: String) throws {
        guard condition() else { throw Failure(name) }
        passed += 1
        print("PASS \(name)")
        fflush(stdout)
    }

    static func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            _ = RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.02)))
        }
    }

    static func wait(_ name: String, _ condition: () -> Bool) throws {
        let end = Date().addingTimeInterval(35)
        while !condition(), Date() < end { pump(0.02) }
        try check(condition(), name)
    }

    static func main() {
        do { try run() }
        catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }

    static func run() throws {
        guard let expectedHome = ProcessInfo.processInfo.environment["PORTPILOT_REGRESSION_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.path == expectedHome else {
            throw Failure("refusing to run without an isolated home")
        }
        UserDefaults.standard.setVolatileDomain([
            "GuardedPorts": [Int](), "ReservedPorts": [Int](),
            "ShowNotifications": false, "BackgroundMonitoring": false,
            "AutoRefreshInterval": 1, "autoRefresh": false
        ], forName: UserDefaults.argumentDomain)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // The combined lsof query can exit 1 if either protocol has no matches.
        // Keep both present even when the transient TCP listener is released.
        let baselineTCP = try LoopbackFixture()
        let baselineUDP = try LoopbackFixture(datagram: true)
        defer { baselineTCP.close(); baselineUDP.close() }
        let model = PortViewModel(startThreatMonitor: false)
        try check(model.portGuard.guardedPorts.isEmpty, "Guard stays disarmed")
        try check(!model.threatMonitor.isMonitoring, "threat polling stays off")
        let notifications = NotificationManager(registerWithSystem: false)
        var controller: MenuBarController? = MenuBarController(portViewModel: model, notificationManager: notifications)
        if CommandLine.arguments.contains("--deny-discovery") {
            try wait("OS-denied discovery is reported") { !model.isLoading && model.errorMessage != nil }
            try check(model.lastRefresh == nil, "discovery failure never claims successful refresh")
            try check(model.timelineChangeCount(since: .distantPast) == 0, "discovery failure emits no lifecycle events")
            controller!.regressionResetGlance()
            try check(controller!.regressionTooltip.contains("no successful port scan yet"), "native tooltip distinguishes unavailable discovery from empty success")
            print("PASS \(passed) native discovery-failure checks")
            return
        }
        let canvas = CGSize(width: 300, height: 150)
        let viewport = MapViewport().changed(factor: 2, within: canvas)
        let east = viewport.panned(.right, within: canvas)
        try check(east.zoom == 2 && east.offset.width == -75 &&
                  east.panned(.left, within: canvas) == viewport &&
                  east.panned(.right, within: canvas).panned(.right, within: canvas).offset.width == -150,
                  "keyboard and accessibility pan retain zoom and clamp at the edge")
        let listenerFixture = PortProcess(port: 9050, protocolName: "udp", pid: 8723, user: "fixture", command: "service")
        let criteria = PortViewModel.ListenerCriteria(search: "8723", transport: .udp)
        try check(criteria.matches(listenerFixture) && !PortViewModel.ListenerCriteria(search: "8723", transport: .tcp).matches(listenerFixture),
                  "menu and main listener criteria match PID and protocol together")
        model.selectedCategory = .favorites
        model.showMenuListeners(criteria)
        try check(model.selectedCategory == .all && model.selectedProtocol == .udp && model.searchText == "8723",
                  "matching listeners replace conflicting main window filters")
        model.clearFilters()
        let countryRows = [("fixture-a", "127.0.0.1:8000"), ("fixture-b", "127.0.0.1:9000")].map {
            EstablishedConnection(localAddress: "127.0.0.1:3030", remoteAddress: $0.1, state: "ESTABLISHED",
                                  pid: 123, processName: $0.0, user: "fixture")
        }
        let countries = CountrySnapshot(groups: [.init(id: .local, rows: [countryRows[0]]),
                                                .init(id: .unknown, rows: [countryRows[1]])],
                                       initial: nil, date: Date(), stale: false)
        try check(countries.rows(in: nil, search: "fixture-b").count == 1 &&
                  countries.rows(in: .local, search: "fixture-b").isEmpty,
                  "all groups searches every group and a selected group stays scoped")
        let now = Date()
        func fix(latitude: Double, longitude: Double, age: TimeInterval = 0, accuracy: Double = 200) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: longitude), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-age))
        }
        let westPin = MacMapLocation.mapPoint(for: fix(latitude: 37.76, longitude: -122.42), now: now)
        let eastPin = MacMapLocation.mapPoint(for: fix(latitude: 17.39, longitude: 78.49), now: now)
        try check(westPin != nil && eastPin != nil && (westPin?.x ?? 0) < (eastPin?.x ?? 0),
                  "the Mac pin uses the longitude from the device fix")
        try check(westPin == MacMapLocation.mapPoint(for: fix(latitude: 37.77, longitude: -122.43), now: now) &&
                  MacMapLocation.mapPoint(for: fix(latitude: 37.76, longitude: -122.42, age: 61), now: now) == nil &&
                  MacMapLocation.mapPoint(for: fix(latitude: 37.76, longitude: -122.42, accuracy: -1), now: now) == nil,
                  "the Mac pin rounds its coordinate and discards stale or invalid fixes")
        let emptyStates = [CountrySnapshot(groups: [], initial: nil, date: nil, stale: false),
                           CountrySnapshot(groups: [], initial: nil, date: nil, stale: true),
                           CountrySnapshot(groups: [], initial: nil, date: Date(), stale: false),
                           CountrySnapshot(groups: [], initial: nil, date: Date(), stale: true), countries]
        try check(Set(emptyStates.map(\.emptyMessage)).count == 5,
                  "waiting, failed, latest empty, stale empty and filtered empty have separate messages")
        let zoomed = MapViewport().changed(factor: 30, translation: CGSize(width: -5000, height: 5000), within: canvas)
        try check(zoomed.zoom == 8 && zoomed.offset == CGSize(width: -1050, height: 525) &&
                  zoomed.changed(factor: 0.1, within: canvas) == MapViewport(),
                  "country zoom and pan clamp at map bounds and reset at full extent")
        try check(AppDelegate.showOverviewAtLaunch(login: false, service: false) &&
                  !AppDelegate.showOverviewAtLaunch(login: true, service: false) &&
                  !AppDelegate.showOverviewAtLaunch(login: false, service: true),
                  "manual launch shows Overview and automatic launches stay quiet")
        try check(MainWindowNavigation().selectedTab == .overview && MainTab.allCases.first == .overview,
                  "the workspace opens on Overview")
        let history = OverviewHistory()
        let point = OverviewHistory.Point(date: Date(), bytes: nil, active: 0, window: 5, allowed: nil, blocked: nil)
        let initialRevision = history.revision
        history.append(point, revision: initialRevision)
        history.togglePause()
        history.append(point, revision: history.revision)
        try check(!history.canSample(history.revision) && history.points.count == 1,
                  "reopening a paused Overview cannot start a sample")
        history.togglePause()
        history.append(point, revision: initialRevision)
        try check(history.points.count == 1 && history.canSample(history.revision),
                  "resume rejects a sample from before pause")
        history.append(point, revision: history.revision)
        try check(history.points.count == 2, "resume accepts new Overview points")
        try check(OverviewHistory.mapStatus(last: nil, failed: false) == "Sampling TCP connections…" &&
                  OverviewHistory.mapStatus(last: nil, failed: true) == "TCP unavailable" &&
                  OverviewHistory.mapStatus(last: Date(), failed: true) != nil &&
                  OverviewHistory.mapStatus(last: Date(), failed: false) == nil,
                  "map status distinguishes pending, failed, stale and current snapshots")
        let endpoints = ["127.0.0.1:8000", "[::1]:443", "127.0.0.1:8000", "2001:db8::1", "127.0.0.1:9000"]
        let snapshot = endpoints.map {
            EstablishedConnection(localAddress: "127.0.0.1:3030", remoteAddress: $0, state: "ESTABLISHED",
                                  pid: 123, processName: "Example", user: "fixture")
        }
        let nodes = ConnectionMap.Node.ranked(snapshot)
        try check(nodes.map(\.id) == [8000, 443, 9000] && nodes.map(\.count) == [2, 1, 1],
                  "the schematic ranks observed remote ports and ignores ambiguous suffixes")
        try check(nodes.allSatisfy {
            ConnectionSearch(field: .remote, query: String($0.id)).results(in: snapshot).count == $0.count
        }, "every map destination opens the corresponding connection filter")
        try check(MainTab.networkTools == [.network, .firewall, .rules, .vpn],
                  "network, firewall, rules and VPN are reachable directly from the menu bar")
        try check(MainTab.allCases.firstIndex(of: .rules) == MainTab.allCases.firstIndex(of: .firewall).map { $0 + 1 },
                  "Rules follows Firewall in the workspace")
        try check(MainTab.networkTools.allSatisfy { tab in
            MainTab.allCases.contains(tab) && NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil) != nil
        }, "network shortcuts have visible icons and workspace destinations")
        try check(VPNService.status(.invalid) == .unknown, "unavailable VPN status stays unknown")
        try check(VPNService.status(.connecting) == .connecting &&
                  VPNService.status(.disconnecting) == .disconnecting, "pending VPN changes stay distinct")
        try check(VPNService.status(.connected) == .connected &&
                  VPNService.status(.disconnected) == .disconnected, "VPN reflects the system connection status")
        try check(PortViewModel.combinedAlertState(
            connectionCritical: false, connectionWarning: false, connectionDegraded: false,
            threatStatus: .degraded, threatSeverity: .critical
        ) == .degraded, "stale threat critical is degraded, not current")
        try check(PortViewModel.combinedAlertState(
            connectionCritical: false, connectionWarning: false, connectionDegraded: false,
            threatStatus: .paused, threatSeverity: .critical
        ) == .normal, "paused stale threat findings do not page")
        try check(PortViewModel.combinedAlertState(
            connectionCritical: false, connectionWarning: false, connectionDegraded: true,
            threatStatus: .current, threatSeverity: .critical
        ) == .critical, "current threat critical outranks connection degradation")
        try check(PortViewModel.combinedAlertState(
            connectionCritical: true, connectionWarning: false, connectionDegraded: false,
            threatStatus: .degraded, threatSeverity: .warning
        ) == .critical, "current connection critical outranks threat degradation")
        try check(PortViewModel.combinedAlertState(
            connectionCritical: false, connectionWarning: true, connectionDegraded: false,
            threatStatus: .degraded, threatSeverity: .warning
        ) == .degraded, "degradation outranks noncritical stale status")
        try wait("initial production discovery completes") { model.lastRefresh != nil && !model.isLoading }
        try check(model.ports.contains { baselineTCP.matches($0) }, "discovery finds owned loopback TCP listener")
        try check(model.ports.contains { baselineUDP.matches($0, protocolName: "udp") }, "discovery finds owned loopback UDP socket")
        controller!.regressionResetGlance()
        try check(controller!.regressionTitle.isEmpty, "glance reset immediately clears badge")
        try check(!controller!.isPanelShown, "popover starts closed")

        let fixture = try LoopbackFixture()
        try wait("closed popover discovers loopback listener") { model.ports.contains { fixture.matches($0) } && !model.isLoading }
        try wait("closed popover updates native badge") { (Int(controller!.regressionTitle) ?? 0) >= 1 }
        fixture.close()
        try wait("closed popover discovers listener release") { !model.ports.contains { fixture.matches($0) } && !model.isLoading }
        try wait("native badge includes listener release") { (Int(controller!.regressionTitle) ?? 0) >= 2 }

        // A direct log mutation must reach AppKit well before the 5-second
        // fallback metrics timer. This catches a pre-mutation Combine read.
        controller!.regressionResetGlance()
        model.activityLog.add(source: "regression", message: "synthetic bind", level: .info, port: fixture.port, event: .bound)
        pump(0.15)
        try check((Int(controller!.regressionTitle) ?? 0) >= 1, "published change renders after mutation")

        let settings = AppSettings.shared
        let startingLayout = settings.visualTheme
        let startingSkin = settings.colorSkin
        let startingFont = settings.selectedFont
        let startingMonoFont = settings.selectedMonoFont
        settings.colorSkin = try InterfaceSkin.parse(InterfaceSkin.sandalwood.json())
        settings.selectedFont = "Helvetica"
        settings.selectedMonoFont = "Menlo"
        for layout in VisualTheme.allCases {
            settings.visualTheme = layout
        }
        try check(settings.selectedFont == "Helvetica" && settings.selectedMonoFont == "Menlo",
                  "switching workspace layouts preserves custom fonts")
        try check(settings.colorSkin == .sandalwood && ThemePalette.current.accent.dark ==
                  ThemeColorPair.hex(InterfaceSkin.sandalwood.dark.accent).dark,
                  "switching workspace layouts preserves the active JSON skin")
        settings.visualTheme = startingLayout
        settings.colorSkin = startingSkin
        settings.selectedFont = startingFont
        settings.selectedMonoFont = startingMonoFont
        settings.autoRefreshInterval = 2
        try check(controller!.regressionInterval == 2, "interval changes while closed")
        settings.autoRefreshInterval = 0
        try check(controller!.regressionInterval == 1, "invalid interval is clamped")
        settings.autoRefresh = true
        try wait("settle any scan before timer handoff") { !model.isLoading }
        let handedOff = model.lastRefresh
        pump(1.3)
        try check(model.lastRefresh == handedOff, "menu timer yields to app-wide auto-refresh")
        let delegate = AppDelegate(viewModel: model)
        delegate.regressionObserveRefreshSettings()
        settings.refreshInterval = 1
        try check(delegate.regressionAutoRefreshInterval == 1, "app timer observes interval changes")
        try wait("app-wide timer completes production discovery") {
            model.lastRefresh != handedOff && !model.isLoading && !model.isLoadingAllConnections
        }
        settings.refreshInterval = 0
        try check(delegate.regressionAutoRefreshInterval == 1, "app-wide timer clamps invalid interval")
        settings.autoRefresh = false
        try check(delegate.regressionAutoRefreshInterval == nil, "disabling auto-refresh removes app timer")
        let resumedDate = model.lastRefresh
        try wait("menu polling resumes after auto-refresh disabled") { model.lastRefresh != resumedDate && !model.isLoading }
        delegate.regressionStopRefreshObservation()

        // Busy discovery must not be replaced by a background request.
        settings.autoRefresh = true
        let busyDate = model.lastRefresh
        model.isLoading = true
        model.isLoadingAllConnections = true
        model.refreshInBackground(includeConnections: true)
        pump(0.1)
        try check(model.isLoading && model.isLoadingAllConnections && model.lastRefresh == busyDate, "busy snapshots are not superseded")
        model.isLoading = false
        model.isLoadingAllConnections = false

        let oldDate = model.lastRefresh
        let oldCount = model.totalCount
        let oldChanges = model.timelineChangeCount(since: .distantPast)
        model.portRangeStart = "-1"
        model.refreshPorts()
        try check(model.errorMessage != nil && !model.isLoading, "invalid scan is reported")
        try check(model.lastRefresh == oldDate && model.totalCount == oldCount, "failed scan preserves successful snapshot")
        try check(model.timelineChangeCount(since: .distantPast) == oldChanges, "failed scan does not advance timeline")
        model.portRangeStart = ""

        let first = try LoopbackFixture()
        let second = try LoopbackFixture()
        defer { first.close(); second.close() }
        model.refreshPorts()
        try wait("full snapshot contains both range fixtures") { !model.isLoading && model.ports.contains { $0.port == first.port } && model.ports.contains { $0.port == second.port } }
        let rangeStart = Date()
        model.portRangeStart = String(first.port)
        model.portRangeEnd = String(first.port)
        model.refreshPorts()
        try wait("range-limited scan completes") { !model.isLoading }
        model.portRangeStart = ""
        model.portRangeEnd = ""
        model.refreshPorts()
        try wait("full scan after range completes") { !model.isLoading }
        try check(!model.logs.contains { $0.timestamp > rangeStart && $0.portNumber == second.port && ($0.event == .bound || $0.event == .freed) }, "range view never invents lifecycle events")

        controller!.showPopover()
        try check(controller!.isPanelShown, "native popover opens")
        try check(controller!.regressionPanelVisible, "native panel is visible in AppKit")
        try check(controller!.regressionTitle.isEmpty, "opening popover clears badge synchronously")
        controller!.regressionDismiss()
        try check(!controller!.isPanelShown, "native popover closes")
        try wait("popover-triggered scan settles") { !model.isLoading && !model.isLoadingAllConnections }
        settings.autoRefresh = false
        let closedDate = model.lastRefresh
        try wait("polling survives open-close lifecycle") { model.lastRefresh != closedDate && !model.isLoading }

        // A corrupt alert-list must degrade the main connection snapshot,
        // preserve the last good data, and recover only after a checked read.
        guard let successfulConnectionDate = model.lastSuccessfulAllConnectionsRefresh else {
            throw Failure("connection refresh never completed successfully")
        }
        let successfulConnectionCount = model.allConnections.count
        let connectionMetrics = LiveMetricsHistory()
        connectionMetrics.start(viewModel: model)
        let successfulMetricSamples = connectionMetrics.connections.count
        let policyDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".portpilot")
        try FileManager.default.createDirectory(at: policyDirectory, withIntermediateDirectories: true)
        let policyURL = policyDirectory.appendingPathComponent("blocklist.txt")
        try Data([0xff]).write(to: policyURL)
        model.refreshAllConnections()
        try wait("corrupt alert-list degrades connection refresh") {
            !model.isLoadingAllConnections && model.allConnectionsError != nil
        }
        try check(model.lastSuccessfulAllConnectionsRefresh == successfulConnectionDate, "failed connection refresh keeps last-success time")
        try check(model.allConnections.count == successfulConnectionCount, "failed connection refresh keeps last-good observations")
        try check(model.alertState == .degraded, "failed connection refresh propagates degraded status")
        pump(0.1)
        try check(controller!.regressionTooltip.contains("connection scan incomplete"), "menubar tooltip reports degraded connections")
        pump(2.2)
        try check(connectionMetrics.connections.count == successfulMetricSamples, "degraded connection data does not enter metric history")
        try FileManager.default.removeItem(at: policyURL)
        model.refreshAllConnections()
        try wait("connection refresh recovers after policy read succeeds") {
            !model.isLoadingAllConnections && model.allConnectionsError == nil &&
                model.lastSuccessfulAllConnectionsRefresh != successfulConnectionDate
        }
        pump(2.2)
        try check(connectionMetrics.connections.count > successfulMetricSamples, "connection metric sampling resumes after recovery")
        connectionMetrics.stop()

        // A scan started before teardown can still publish lastRefresh. Exercise
        // that case deliberately and count new starts, including failed scans.
        model.refreshInBackground(includeConnections: false)
        try check(model.isLoading, "a port scan is in flight at controller teardown")
        var newScans = 0
        let observation = model.$isLoading.dropFirst().sink { loading in
            if loading { newScans += 1 }
        }
        defer { observation.cancel() }
        weak var released = controller
        controller = nil
        try wait("in-flight port scan settles after teardown") { !model.isLoading }
        try check(released == nil, "controller releases without timer/subscription cycle")
        pump(1.3)
        try check(newScans == 0, "controller teardown stops background discovery")

        try check(settings.showDockIcon && settings.showMenuBarIcon, "both reopen controls are enabled by default")
        settings.applyDockIconPolicy()
        try wait("Dock icon stays available with the menu bar icon") { app.activationPolicy() == .regular }
        app.delegate = delegate
        delegate.openMainWindow(destination: .overview)
        guard let hub = delegate.regressionHub else { throw Failure("Hub window was not created") }
        try check(hub.isVisible, "Hub opens")
        hub.performClose(nil)
        try check(!hub.isVisible && !delegate.applicationShouldTerminateAfterLastWindowClosed(app),
                  "closing the last Hub window keeps PortPilot running")
        try check(app.activationPolicy() == .regular, "Dock remains available after Hub closes")
        _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        try check(delegate.regressionHub === hub && hub.isVisible, "Dock reopen restores the Hub")
        hub.performClose(nil)
        settings.showDockIcon = false
        try wait("Dock preference still supports menu bar only") { app.activationPolicy() == .accessory }
        app.delegate = nil
        print("PASS \(passed) native regression checks; no real services modified")
    }
}
