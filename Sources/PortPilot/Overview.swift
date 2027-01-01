import SwiftUI

/// The window retains only bounded aggregates between tabs. The cumulative
/// per-process counters used for the next delta live in the visible view task.
final class OverviewHistory: ObservableObject {
    struct Point {
        let date: Date
        let bytes: TrafficSample.Bytes?
        let active: Int?
        let window: Int
        let allowed: Int?
        let blocked: Int?
    }

    @MainActor lazy var countries = CountryStore()
    @Published private(set) var points: [Point] = []
    @Published private(set) var paused = false
    @Published private(set) var revision = 0

    func refresh() {
        if !paused { revision += 1 }
    }

    func togglePause() {
        revision += 1
        paused.toggle()
    }

    func canSample(_ token: Int) -> Bool {
        !paused && token == revision && !Task.isCancelled
    }

    func append(_ point: Point, revision token: Int) {
        guard canSample(token) else { return }
        points = Array((points + [point]).suffix(180))
    }

    static func mapStatus(last: Date?, failed: Bool) -> String? {
        if last == nil { return failed ? "TCP unavailable" : "Sampling TCP connections…" }
        return failed ? "Refresh failed · showing the last TCP snapshot" : nil
    }
}

struct Overview: View {
    @ObservedObject var viewModel: PortViewModel
    @ObservedObject var history: OverviewHistory
    let open: (MainTab, UUID?, ConnectionSearch) -> Void

    #if PORTPILOT_NETWORK_FILTER
    @ObservedObject private var filter = FilterClient.siteSession
    #endif

    @State private var window = 5
    @State private var linkCheck = false
    @State private var newRoute = false
    @State private var services: [VPNService]?
    @State private var vpnChecked = false
    @State private var relays: [UUID: RelaySnapshot] = [:]
    @State private var countersFailed = false
    @State private var showingPorts = false
    @State private var explorer: CountrySnapshot?
    @State private var nodes: [ConnectionMap.Node] = []

    private struct Receipt: Identifiable {
        let scope: String
        let route: UUID?
        let decision: SiteFirewall.Decision
        var id: UUID { decision.id }
    }

    private var cutoff: Date { Date().addingTimeInterval(-Double(window * 60)) }
    private var points: [OverviewHistory.Point] { history.points.filter { $0.date >= cutoff } }
    private var active: Int? {
        viewModel.lastSuccessfulAllConnectionsRefresh == nil ? nil : viewModel.allConnections.count
    }

    private var receipts: [Receipt] {
        let since = cutoff
        var rows: [Receipt] = []
        func add(_ sites: SiteFirewall, _ scope: String, _ id: UUID?) {
            for decision in sites.history where decision.date >= since {
                rows.append(Receipt(scope: scope, route: id, decision: decision))
            }
        }
        #if PORTPILOT_NETWORK_FILTER
        if filter.connected { add(filter.sites, filter.overviewTarget, nil) }
        #endif
        for route in viewModel.proxySessions {
            if let name = route.agentRoute?.name, let sites = relays[route.id]?.sites {
                add(sites, name, route.id)
            }
        }
        return rows.sorted { $0.decision.date > $1.decision.date }
    }

    private var filterStatus: String {
        #if PORTPILOT_NETWORK_FILTER
        if filter.connected { return filter.overviewStatus }
        return filter.setup == .enabled ? "Enabled · disconnected" : filter.setup.rawValue
        #else
        return "Route rules only"
        #endif
    }

    private var vpnStatus: String {
        guard vpnChecked else { return "Checking…" }
        guard let services else { return "Status unavailable" }
        if services.isEmpty { return "None listed" }
        if services.count == 1 { return services[0].state.rawValue }
        let count = services.filter { $0.state == .connected }.count
        return "\(count) connected · \(services.count) listed"
    }

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width < 790
            let rows = receipts
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if viewModel.allConnectionsError != nil {
                        NetworkNotice(message: active == nil ? "TCP discovery failed. Retry to get a snapshot." :
                            "TCP refresh failed. Showing the last successful connections.")
                    }
                    metrics(rows, compact: compact)
                    let layout = compact ? AnyLayout(VStackLayout(spacing: 14)) :
                        AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    layout {
                        mapCard.frame(height: 236)
                        routeCard.frame(width: compact ? nil : min(375, frame.size.width * 0.35), height: 236)
                    }
                    layout {
                        trafficCard.frame(height: 186)
                        appsCard.frame(width: compact ? nil : min(375, frame.size.width * 0.35), height: 186)
                    }
                    decisions(rows)
                }.padding(compact ? 16 : 22)
            }
        }
        .background(Theme.Surface.windowBackground)
        .themedSheet(isPresented: $linkCheck) { WebsiteInspector() }
        .onReceive(viewModel.$lastSuccessfulAllConnectionsRefresh) { _ in
            nodes = ConnectionMap.Node.ranked(viewModel.allConnections)
        }
        .themedSheet(item: $explorer) { item in
            CountryExplorer(snapshot: item, macLocation: history.countries.macLocation) { connection in
                open(.network, nil, .init(query: connection.remoteAddress))
            }
        }
        .task(id: history.revision) { [revision = history.revision] in await sample(revision) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Overview").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            if let last = viewModel.lastSuccessfulAllConnectionsRefresh {
                HStack(spacing: 5) {
                    Circle().fill(viewModel.allConnectionsError == nil ? Theme.Status.connected : Theme.Status.warning)
                        .frame(width: 6, height: 6)
                    Text(last, style: .time).monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary).accessibilityLabel("TCP snapshot at \(last.formatted())")
            } else {
                Text(viewModel.allConnectionsError == nil ? "Sampling…" : "Unavailable").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { linkCheck = true } label: { Label("Website Inspector", systemImage: "globe") }
                .help("Check links offline, inspect a remote report or request a screenshot")
            Picker("Time window", selection: $window) {
                ForEach([1, 5, 15], id: \.self) { Text("\($0)m").tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 142)
            Button {
                history.togglePause()
            } label: {
                Label(history.paused ? "Resume" : "Pause", systemImage: history.paused ? "play.fill" : "pause.fill")
            }.help("Pause or resume Overview sampling only")
            Button { history.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(history.paused)
                .keyboardShortcut("r", modifiers: .command).accessibilityLabel("Refresh Overview")
        }
    }

    @MainActor private func sample(_ revision: Int) async {
        var baseline: TrafficSample?
        var last: Date?
        var first = true
        while history.canSample(revision) {
            let visible = NSApp.windows.contains { $0 is PortPilotWindow && $0.title == "PortPilot" && $0.occlusionState.contains(.visible) }
            if first || visible {
                if !viewModel.isLoadingAllConnections { viewModel.refreshAllConnections() }
                #if PORTPILOT_NETWORK_FILTER
                if filter.connected {
                    filter.refreshOverview()
                } else if first {
                    await filter.inspect()
                }
                guard history.canSample(revision) else { return }
                #endif
                let result = await Task.detached(priority: .utility) {
                    (try? TrafficSample.read(), VPNService.read())
                }.value
                guard history.canSample(revision) else { return }
                services = result.1
                vpnChecked = true
                let now = Date()
                var delta: TrafficSample.Bytes?
                if let previous = baseline, let last, (0...12).contains(now.timeIntervalSince(last)) {
                    delta = result.0?.change(since: previous)
                }
                countersFailed = result.0 == nil
                baseline = result.0
                last = now
                relays = Dictionary(uniqueKeysWithValues: viewModel.proxySessions.compactMap { route in
                    TCPProxyManager.shared.networkSnapshot(id: route.id).map { (route.id, $0) }
                })
                let rows = receipts
                history.append(.init(date: now, bytes: delta, active: viewModel.allConnectionsError == nil ? active : nil,
                                     window: window, allowed: count(rows, allowed: true), blocked: count(rows, allowed: false)),
                               revision: revision)
                first = false
            } else {
                baseline = nil
                last = nil
            }
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
        }
    }

    private func count(_ rows: [Receipt], allowed: Bool) -> Int? {
        guard !rows.isEmpty else { return nil }
        return rows.filter {
            let outcome = $0.decision.outcome
            return allowed ? (outcome == .allowed || outcome == .exception) : outcome == .blocked
        }.count
    }

    private func metrics(_ rows: [Receipt], compact: Bool) -> some View {
        let samples = points
        let values = samples.compactMap(\.bytes)
        let total = values.reduce(0.0) { $0 + Double($1.total) }
        let allows = count(rows, allowed: true)
        let blocks = count(rows, allowed: false)
        return HStack(spacing: compact ? 8 : 13) {
            metric("Active TCP", "point.3.connected.trianglepath.dotted", active.map(String.init),
                   viewModel.allConnectionsError != nil ? "Stale" : "Last snapshot", Theme.Section.local,
                   samples.map { $0.active.map(Double.init) }) { open(.network, nil, .init()) }
            metric("Allowed", "checkmark.shield", allows.map(String.init), allows == nil ? "No receipts" : "Site decisions",
                   Theme.Status.connected, samples.map { $0.window == window ? $0.allowed.map(Double.init) : nil }) { open(.firewall, nil, .init()) }
            metric("Blocked", "shield.slash", blocks.map(String.init), blocks == nil ? "No receipts" : "Site decisions",
                   Theme.Status.error, samples.map { $0.window == window ? $0.blocked.map(Double.init) : nil }) { open(.firewall, nil, .init()) }
            metric("Traffic", "arrow.up.arrow.down", values.isEmpty ? nil : Self.bytes(total),
                   countersFailed ? "Counters unavailable" : values.isEmpty ? "Collecting…" : "Observed bytes",
                   Theme.Section.proxy, samples.map { $0.bytes.map { Double($0.total) } }) { open(.network, nil, .init()) }
        }
    }

    private func metric(_ title: String, _ icon: String, _ value: String?, _ caption: String, _ color: Color,
                        _ values: [Double?], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(title).font(.callout.weight(.medium)) } icon: { Image(systemName: icon).foregroundStyle(color) }
                HStack(spacing: 4) {
                    Text(value ?? "—").font(.system(size: 26, weight: .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.58).layoutPriority(1)
                    Spacer(minLength: 0)
                    OverviewSparkline(values: values, tint: color).frame(minWidth: 18, maxWidth: 66, maxHeight: 26)
                }
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.padding(13).overviewCard()
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(showingPorts ? "TCP peers" : "Likely outbound")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                    .help("Established TCP excluding known local listener ports. Direction is estimated.")
                Spacer(minLength: 0)
                Picker("Map mode", selection: $showingPorts) {
                    Text("Countries").tag(false)
                    Text("Ports").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 149).controlSize(.small)
                Button {
                    if showingPorts { open(.network, nil, .init()) }
                    else { explore(nil) }
                } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .disabled(!showingPorts && active == nil)
                .help(showingPorts ? "View connections" : "Expand map and browse endpoints")
                .accessibilityLabel(showingPorts ? "View connections" : "Expand map and browse endpoints")
            }
            if showingPorts {
                ConnectionMap(nodes: nodes, status: mapStatus) { port in open(.network, nil, .init(field: .remote, query: String(port))) }
                Text("Top remote ports  ·  Select a port to see connections").font(.caption).foregroundStyle(.secondary)
            } else {
                CountrySummary(store: history.countries, rows: viewModel.allConnections, ports: viewModel.ports,
                               select: explore, status: mapStatus)
            }
        }.padding(15).overviewCard()
    }

    private var mapStatus: String? {
        OverviewHistory.mapStatus(last: viewModel.lastSuccessfulAllConnectionsRefresh,
                                  failed: viewModel.allConnectionsError != nil)
    }

    private func explore(_ region: EndpointCountries.Region?) {
        guard let last = viewModel.lastSuccessfulAllConnectionsRefresh else { return }
        let groups = EndpointCountries.groups(viewModel.allConnections, ports: viewModel.ports, using: history.countries.index)
        explorer = CountrySnapshot(groups: groups, initial: region, date: last,
                                   stale: viewModel.allConnectionsError != nil)
    }

    private var routeCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            section("Routes & VPN", action: "Manage") { open(.vpn, nil, .init()) }
            routeRow("shield.lefthalf.filled", "Firewall", filterStatus, Theme.Status.warning) {
                open(.firewall, nil, .init())
            }
            routeRow(MainTab.rules.symbol, "Rules", "Site and process policies", Theme.paletteAccent) {
                open(.rules, nil, .init())
            }
            routeRow("lock.shield", "VPN", vpnStatus, Theme.Section.proxy) { open(.vpn, nil, .init()) }
            Divider()
            if viewModel.proxySessions.isEmpty {
                routeRow("plus.circle", "New tunnel", "Local proxy", Theme.paletteAccent) { newRoute = true }
                Text("Use an existing SOCKS5 or HTTP CONNECT gateway.")
                    .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 9) {
                        ForEach(viewModel.proxySessions) { route in
                            let state = relays[route.id]
                            let status = state.map { "\($0.flows.count) · \($0.policy.rawValue)" } ?? "Pending"
                            routeRow("arrow.triangle.branch", route.agentRoute?.name ?? "Quick Proxy",
                                     ":\(String(route.listenPort))  \(status)", Theme.paletteAccent) {
                                open(.network, route.id, .init())
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(15).overviewCard()
        .themedSheet(isPresented: $newRoute) {
            NewAgentRoute { session in
                viewModel.proxySessions.append(session)
                newRoute = false
                open(.network, session.id, .init())
            }
        }
    }

    private func routeRow(_ icon: String, _ label: String, _ value: String, _ color: Color,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 27, height: 27)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                Text(label).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 0)
                Text(value).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(label + " · " + value)
    }

    private var trafficCard: some View {
        let series = points
        let pairs = series.compactMap(\.bytes)
        let received = pairs.reduce(0.0) { $0 + Double($1.received) }
        let sent = pairs.reduce(0.0) { $0 + Double($1.sent) }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Traffic").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !pairs.isEmpty {
                    Label(Self.bytes(received), systemImage: "arrow.down").foregroundStyle(Theme.Status.connected)
                        .accessibilityLabel("Received \(Self.bytes(received))")
                    Label(Self.bytes(sent), systemImage: "arrow.up").foregroundStyle(Theme.Section.proxy)
                        .accessibilityLabel("Sent \(Self.bytes(sent))")
                }
            }
            if pairs.isEmpty {
                Spacer()
                Text(countersFailed ? "Traffic counters unavailable." : history.paused ? "Sampling paused." :
                    "Waiting for two consecutive samples…").foregroundStyle(.secondary)
                Spacer()
            } else {
                TrafficBars(points: series, minutes: window)
            }
            Text("Visible processes  ·  Sampled while Overview is open  ·  Gaps excluded")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(15).overviewCard()
    }

    private static func bytes(_ number: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(number, 9.0e18)), countStyle: .file)
    }

    private var appsCard: some View {
        let groups = Dictionary(grouping: viewModel.allConnections, by: \.pid)
        let top = groups.keys.sorted {
            let a = groups[$0]?.count ?? 0, b = groups[$1]?.count ?? 0
            return a == b ? $0 < $1 : a > b
        }.prefix(4)
        let maxCount = top.first.flatMap { groups[$0]?.count } ?? 1
        return VStack(alignment: .leading, spacing: 10) {
            section("Top apps", action: "All TCP") { open(.network, nil, .init()) }
            if top.isEmpty {
                Text(active == nil ? "Waiting for a snapshot." : "No established connections.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(top), id: \.self) { pid in
                if let connections = groups[pid], let app = connections.first {
                    Button { open(.network, nil, .init(field: .pid, query: String(pid))) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "app.fill").foregroundStyle(Theme.Section.local)
                            Text(verbatim: app.processName).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            GeometryReader { proxy in
                                Capsule().fill(Theme.paletteAccent)
                                    .frame(width: proxy.size.width * CGFloat(connections.count) / CGFloat(maxCount))
                            }.frame(width: 72, height: 5).background(.primary.opacity(0.08), in: Capsule())
                            Text(String(connections.count)).monospacedDigit().frame(minWidth: 22, alignment: .trailing)
                        }.frame(height: 20).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel("\(app.processName), PID \(String(pid)), \(connections.count) TCP connections")
                    .help("Filter by PID \(String(pid))")
                }
            }
            Spacer(minLength: 0)
        }.padding(15).overviewCard()
    }

    private func decisions(_ rows: [Receipt]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            section("Recent site decisions", action: "Firewall") { open(.firewall, nil, .init()) }
            if rows.isEmpty {
                Text("No recorded decisions in this window. Review rules and recording in Firewall.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Retained receipts only  ·  \(rows.count) recorded in \(window)m")
                    .foregroundStyle(.secondary).font(.caption)
                ForEach(rows.prefix(6)) { row in
                    Divider()
                    Button { open(.firewall, row.route, .init()) } label: {
                        HStack {
                            Text(row.decision.date, style: .time).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                            Text(verbatim: row.scope).lineLimit(1).frame(width: 140, alignment: .leading)
                            Text(verbatim: row.decision.rule ?? "No matching rule").lineLimit(1).foregroundStyle(.secondary)
                            Spacer()
                            Text(row.decision.outcome.rawValue.capitalized).fontWeight(.semibold)
                                .foregroundStyle(row.decision.outcome == .blocked ? Theme.Status.error : Color.primary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding(15).overviewCard()
    }

    private func section(_ title: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: perform) {
                HStack(spacing: 4) {
                    Text(action)
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                }.foregroundStyle(Theme.paletteAccent)
            }.buttonStyle(.plain)
        }
    }
}

private extension View {
    func overviewCard() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.Surface.groupedFill, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.Surface.groupedStroke))
            .contentShape(Rectangle())
    }
}

private struct OverviewSparkline: View {
    let values: [Double?]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let valid = values.compactMap { $0 }
            let low = valid.min() ?? 0
            let range = max(1, (valid.max() ?? 0) - low)
            var path = Path()
            var start = true
            for (index, value) in values.enumerated() {
                guard let value else { start = true; continue }
                let x = size.width * Double(index) / Double(values.count - 1)
                let y = size.height - 2 - (size.height - 4) * (value - low) / range
                let point = CGPoint(x: x, y: y)
                if start { path.move(to: point); start = false } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(tint), lineWidth: 1.65)
        }.accessibilityHidden(true)
    }
}

private struct TrafficBars: View {
    let points: [OverviewHistory.Point]
    let minutes: Int

    var body: some View {
        Canvas { context, size in
            let now = points.last?.date ?? Date()
            let slots = min(60, minutes * 12)
            let width = size.width / Double(slots)
            var incoming = [Double](repeating: 0, count: slots)
            var outgoing = incoming
            for point in points {
                guard let bytes = point.bytes else { continue }
                let age = now.timeIntervalSince(point.date)
                let slot = slots - 1 - Int(age / Double(60 * minutes) * Double(slots))
                guard incoming.indices.contains(slot) else { continue }
                incoming[slot] += Double(bytes.received)
                outgoing[slot] += Double(bytes.sent)
            }
            let high = max(zip(incoming, outgoing).map(+).max() ?? 0, 1)
            for i in 0...3 {
                let y = size.height * Double(i) / 3
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.primary.opacity(0.08)))
            }
            for i in incoming.indices {
                let x = width * Double(i)
                let down = incoming[i] / high * size.height
                let up = outgoing[i] / high * size.height
                let w = min(20, width * 0.74)
                context.fill(Path(CGRect(x: x, y: size.height - down, width: w, height: down)),
                             with: .color(Theme.Status.connected))
                context.fill(Path(CGRect(x: x, y: size.height - down - up, width: w, height: up)),
                             with: .color(Theme.Section.proxy))
            }
        }.accessibilityHidden(true)
    }
}
