import SwiftUI

struct NetworkPanel: View {
    @ObservedObject var viewModel: PortViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var newRoute = false
    @State private var showingSites = false
    #if PORTPILOT_NETWORK_FILTER
    @State private var processPolicies = false
    #endif
    @State private var search = ConnectionSearch()

    init(viewModel: PortViewModel, listener: UUID? = nil) {
        self.viewModel = viewModel
        _selected = State(initialValue: listener)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Network", systemImage: "network").font(.title2.bold())
                Spacer()
                ActivityButton(store: viewModel.activityRuns)
                Button { showingSites = true } label: { Label("Site firewall…", systemImage: "shield.lefthalf.filled") }
                    .themedSheet(isPresented: $showingSites) {
                        SiteFirewallPanel(viewModel: viewModel, selected: selected) { selected = $0 }
                    }
                #if PORTPILOT_NETWORK_FILTER
                Button("Process policies…") { processPolicies = true }
                    .themedSheet(isPresented: $processPolicies) { FilterControls(viewModel: viewModel) }
                #endif
                Button("New agent route…") { newRoute = true }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        row("Mac connections", "Snapshot", icon: "desktopcomputer", id: nil)
                        Text("MANAGED").font(.caption.bold()).foregroundStyle(.secondary).padding(.top)
                        if viewModel.proxySessions.isEmpty {
                            Text("Start Quick Proxy from a port or create an agent route here.")
                                .foregroundStyle(.secondary).font(.callout)
                        }
                        ForEach(viewModel.proxySessions) { session in
                            row(session.agentRoute?.name ?? "Quick Proxy",
                                session.isActive ? ":\(session.listenPort)  →  :\(session.targetPort)" : "Starting…",
                                icon: session.agentRoute == nil ? "arrow.left.arrow.right" : "terminal", id: session.id)
                        }
                    }.padding(12)
                }.frame(width: 198).background(Theme.Surface.chromeTint)
                Divider()
                if let session = viewModel.proxySessions.first(where: { $0.id == selected }) {
                    RelayPanel(viewModel: viewModel, session: session).id(session.id).padding()
                } else {
                    macConnections.padding()
                }
            }
        }
        .frame(width: 900, height: 565)
        .themedSheet(isPresented: $newRoute) {
            NewAgentRoute { session in
                viewModel.proxySessions.append(session)
                selected = session.id
                newRoute = false
            }
        }
    }

    private func row(_ title: String, _ detail: String, icon: String, id: UUID?) -> some View {
        let current = selected == id || (id == nil && !viewModel.proxySessions.contains { $0.id == selected })
        return Button { selected = id } label: {
            HStack {
                Image(systemName: icon).frame(width: 20)
                VStack(alignment: .leading) {
                    Text(title).lineLimit(1).fontWeight(.medium)
                    Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true) }
            }
            .padding(8)
            .background(current ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue(detail)
            .accessibilityAddTraits(current ? .isSelected : [])
            .help(title + " · " + detail)
    }

    private var macConnections: some View {
        ConnectionSnapshotView(snapshot: viewModel.allConnections,
                               lastRefresh: viewModel.lastSuccessfulAllConnectionsRefresh,
                               loading: viewModel.isLoadingAllConnections,
                               failure: viewModel.allConnectionsError, search: $search) {
            viewModel.refreshAllConnections()
        }.onAppear {
            if !viewModel.isLoadingAllConnections && viewModel.lastSuccessfulAllConnectionsRefresh == nil {
                viewModel.refreshAllConnections()
            }
        }
    }
}

struct NetworkNotice: View {
    let message: String

    var body: some View {
        Label {
            Text(message).foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct NetworkSearchField: View {
    let label: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button { focused = true } label: { Label("Find", systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .keyboardShortcut("f", modifiers: .command)
                .help("Find (⌘F)").accessibilityLabel("Find in \(label)")
            TextField(label, text: $text).textFieldStyle(.roundedBorder)
                .focused($focused).accessibilityLabel(label)
        }
    }
}

struct ConnectionSnapshotView: View {
    let snapshot: [EstablishedConnection]
    let lastRefresh: Date?
    let loading: Bool
    let failure: String?
    @Binding var search: ConnectionSearch
    let refresh: () -> Void
    @State private var selectedID: EstablishedConnection.ID?

    var body: some View {
        let results = search.results(in: snapshot)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac connections").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Refreshing connections") }
                Button("Refresh", action: refresh).disabled(loading).keyboardShortcut("r", modifiers: .command)
            }
            Text("Sampled TCP connections. An alert-list match flags a connection for review. It does not block traffic.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Picker("Search by", selection: $search.field) {
                    ForEach(ConnectionSearch.Field.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().fixedSize()
                NetworkSearchField(label: search.field == .all ? "Process, PID or endpoint" : "Exact \(search.field.rawValue)",
                                   text: $search.query)
                Toggle("Alert matches", isOn: $search.alertsOnly).toggleStyle(.checkbox)
                    .accessibilityLabel("Only show alert-list matches")
                Button("Reset") { search = ConnectionSearch() }
                    .disabled(search == ConnectionSearch()).accessibilityLabel("Reset connection filters")
            }
            if let error = failure {
                NetworkNotice(message: "Refresh failed. Any results below are stale. \(error)").lineLimit(3).help(error)
            }
            if let problem = search.validation {
                NetworkNotice(message: problem)
            } else if let last = lastRefresh {
                Text("\(results.count) of \(snapshot.count) connections · last snapshot \(last.formatted())")
                    .font(.callout).monospacedDigit()
            }
            List(results, selection: $selectedID) { connection in
                HStack {
                    VStack(alignment: .leading) {
                        Text(connection.processName).lineLimit(2).help(connection.processName)
                        Text("PID \(String(connection.pid))").font(.callout).foregroundStyle(.secondary)
                    }.frame(width: 146, alignment: .leading)
                    Text("\(connection.localAddress)  →  \(connection.remoteAddress)")
                        .font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityLabel("Local \(connection.localAddress), remote \(connection.remoteAddress)")
                    if connection.isBlocklisted {
                        Spacer(minLength: 0)
                        Label("Alert match", systemImage: "flag.fill").font(.callout).fixedSize()
                    }
                }.accessibilityElement(children: .combine)
            }
            .portPilotSurface(panel: true).overlay {
                if results.isEmpty && failure == nil && search.validation == nil {
                    if loading { Text("Refreshing connections…") }
                    else if lastRefresh == nil { Text("No successful snapshot yet.") }
                    else if snapshot.isEmpty { Text("No established connections in this sample.") }
                    else { Text("No matches for these filters.") }
                }
            }
        }
    }
}

struct NewAgentRoute: View {
    let created: (ProxySession) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var gateway: AgentRoute.Gateway = .http
    @State private var listenPort = ""
    @State private var gatewayPort = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("New agent route", systemImage: "terminal").font(.title2.bold())
            Text("Use an existing, trusted proxy on this Mac. Open a separate Terminal for each route. Only clients that honor proxy variables use it.")
            Form {
                TextField("Route name", text: $name, prompt: Text("Japan · agent 2"))
                Picker("Gateway type", selection: $gateway) {
                    ForEach(AgentRoute.Gateway.allCases, id: \.self) { Text($0.rawValue) }
                }
                TextField("Gateway on 127.0.0.1", text: $gatewayPort, prompt: Text("Port of your existing proxy"))
                TextField("PortPilot on 127.0.0.1", text: $listenPort, prompt: Text("Unused port, 1024–65535"))
            }
            Text("Any local process can use this listener. Keep gateway authentication enabled. PortPilot doesn’t verify the exit country, tunnel DNS for all apps or prevent direct connections.")
                .font(.callout).foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start route") {
                    do {
                        let route = try AgentRoute(name: name, gateway: gateway, port: Int(listenPort) ?? 0,
                                                   gatewayPort: Int(gatewayPort) ?? 0)
                        created(try TCPProxyManager.shared.startProxy(listenPort: route.port, targetHost: "127.0.0.1",
                                                                     targetPort: route.gatewayPort, agentRoute: route))
                    } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 490)
    }
}

private struct RelayPanel: View {
    @ObservedObject var viewModel: PortViewModel
    let session: ProxySession
    @State private var snapshot: RelaySnapshot?
    @State private var source = ""
    @State private var tab = "Connections"
    @State private var failure: String?
    @State private var requests = false
    @State private var requestFlow: UUID?
    @State private var grant: NetworkGrant?
    @State private var confirmation: Confirmation?

    private enum Confirmation: String, Identifiable {
        case block = "Block listener", stop = "Stop listener", deny = "Deny source"
        var id: String { rawValue }
    }

    private func refresh() { snapshot = TCPProxyManager.shared.networkSnapshot(id: session.id) }

    @discardableResult private func apply(_ action: RelayAction) -> Bool {
        defer { refresh() }
        do {
            try TCPProxyManager.shared.apply(action, to: session.id)
            failure = nil
            return true
        } catch { failure = error.localizedDescription; return false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading) {
                    Text(session.agentRoute?.name ?? "Quick Proxy").font(.title3.bold()).lineLimit(1)
                    Text(":\(String(session.listenPort))  →  \(session.targetHost):\(String(session.targetPort))")
                        .font(.callout.monospaced()).textSelection(.enabled).lineLimit(1)
                }
                Spacer()
                if session.inspection != .off {
                    Button("Requests") { requestFlow = nil; requests = true }.disabled(!session.isActive)
                }
                Button("Stop…") { confirmation = .stop }
            }
            if let sample = snapshot, session.isActive {
                policyBar(sample)
                if let route = session.agentRoute {
                    HStack {
                        Button("Open Terminal") { openTerminal(route) }
                        Button("Copy launch prefix") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(route.launchPrefix + " ", forType: .string)
                        }
                        Text("\(route.gateway.rawValue) · exit unverified · proxy-aware clients only")
                            .font(.caption).foregroundStyle(.secondary)
                        if sample.sites.active {
                            Label(sample.sites.policy.mode == .allow ? "Allowlist" : "Site blocks", systemImage: "shield.fill").font(.caption)
                        }
                    }.disabled(sample.policy != .forwarding)
                }
                if let failure { Text(failure).foregroundStyle(.red).lineLimit(2) }
                Picker("Show", selection: $tab) {
                    ForEach(["Connections", "Events", "Policies", "MCP"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden()
                switch tab {
                case "Connections": connections(sample)
                case "Policies": rules(sample)
                case "MCP": sharing
                default: events(sample)
                }
            } else {
                Text(session.isActive ? "Listener unavailable." : "Waiting for listener…").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            while !Task.isCancelled {
                refresh()
                if let grant, !grant.active { self.grant = nil }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .onDisappear { grant?.revoke(); grant = nil }
        .themedSheet(isPresented: $requests) {
            HTTPInspectorView(source: .relay(session), viewModel: viewModel, connection: requestFlow)
        }
        .alert(item: $confirmation) { action in
            let scope = action == .deny ? "matching \(source)" : "on this listener"
            let listener = session.agentRoute?.name ?? "Quick Proxy"
            return Alert(title: Text("\(action.rawValue)? \(listener) · port \(String(session.listenPort))"),
                         message: Text("Closes connections \(scope) and rejects new clients in that scope. Other listeners and direct connections are unaffected."),
                         primaryButton: .destructive(Text(action.rawValue)) {
                switch action {
                case .block: apply(.setPolicy(.blocked))
                case .stop: viewModel.stopProxy(id: session.id)
                case .deny: if apply(.denySource(source)) { source = "" }
                }
            }, secondaryButton: .cancel())
        }
    }

    private func policyBar(_ sample: RelaySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(sample.policy == .forwarding ? Color.green : .orange).frame(width: 8, height: 8)
                Text(sample.policy.rawValue.capitalized).bold()
                Text("· \(sample.flows.count) open · \(session.connectionLimit) max").foregroundStyle(.secondary)
                Spacer()
                if sample.policy == .forwarding {
                    Button("Pause") { apply(.setPolicy(.paused)) }
                } else {
                    Button(sample.policy == .blocked ? "Unblock" : "Resume") { apply(.setPolicy(.forwarding)) }
                }
                Button("Block…") { confirmation = .block }.disabled(sample.policy == .blocked)
            }
            Text(sample.policy == .blocked
                ? "This listener rejects all clients until you unblock it. Direct connections are unaffected."
                : "Pause holds both directions and rejects new clients. Idle timeout \(Int(session.idleTimeout))s. Queued writes can finish.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(10).background(Theme.Surface.controlBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func connections(_ sample: RelaySnapshot) -> some View {
        if sample.flows.isEmpty {
            Text("No open connections on this listener.").foregroundStyle(.secondary)
            Spacer()
        } else {
            List(sample.flows) { flow in
                let target = "TCP \(flow.id.uuidString.prefix(6)) from \(flow.source)"
                HStack {
                    if sample.policy == .paused || flow.paused {
                        Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                            .help("Paused").accessibilityLabel("Paused")
                    } else if !flow.targetReady {
                        ProgressView().controlSize(.small).help("Connecting to target")
                            .accessibilityLabel("Connecting to target")
                    } else {
                        Image(systemName: "arrow.left.arrow.right.circle").foregroundStyle(.secondary)
                            .accessibilityLabel("Forwarding")
                    }
                    VStack(alignment: .leading) {
                        Text("TCP \(flow.id.uuidString.prefix(6))  ·  \(flow.source)").font(.callout.monospaced())
                        Text("↑ \(flow.toTarget) B   ↓ \(flow.toClient) B   ·   \(flow.acceptedAt.formatted(date: .omitted, time: .standard))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel("\(flow.toTarget) bytes to target, \(flow.toClient) bytes to client. Connected at \(flow.acceptedAt.formatted(date: .omitted, time: .standard))")
                    }
                    Spacer()
                    if session.inspection != .off {
                        Button("Requests") { requestFlow = flow.id; requests = true }
                            .accessibilityLabel("Requests for \(target)")
                    }
                    Button(flow.paused ? "Resume" : "Pause") {
                        apply(flow.paused ? .resume(flow.id) : .pause(flow.id))
                    }.disabled(sample.policy != .forwarding)
                        .accessibilityLabel(flow.paused ? "Resume \(target)" : "Pause \(target)")
                    Button("Disconnect", role: .destructive) { apply(.disconnect(flow.id)) }
                        .accessibilityLabel("Disconnect \(target)")
                }.buttonStyle(.bordered).controlSize(.small)
                    .contextMenu { denySourceButton(flow.source) }
            }
            .portPilotSurface(panel: true)
        }
    }

    private func denySourceButton(_ address: String) -> some View {
        Button("Deny \(address) on this listener…", role: .destructive) {
            source = address.components(separatedBy: "%")[0]
            confirmation = .deny
        }
    }

    private func events(_ sample: RelaySnapshot) -> some View {
        VStack {
            HStack {
                Toggle("Record events", isOn: Binding(get: { sample.recording }, set: { apply(.recordEvents($0)) }))
                    .toggleStyle(.switch).controlSize(.small)
                Spacer()
                Text("Latest \(sample.events.count) events · \(sample.evicted) older events dropped · memory only")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Clear") { apply(.clearEvents) }.controlSize(.small)
            }
            if !sample.recording {
                Text("Event history paused. Live counts, policies, diagnostics and any HTTP inspection continue.")
                    .font(.callout).foregroundStyle(.orange)
            }
            List(sample.events.reversed()) { event in
                HStack {
                    Text(event.date.formatted(date: .omitted, time: .standard)).frame(width: 86, alignment: .leading)
                    Text(event.kind.title).frame(width: 132, alignment: .leading)
                    Text(event.source ?? "Listener").lineLimit(1)
                    Spacer()
                    if let id = event.connectionID {
                        Text("\(id.uuidString.prefix(6)) · \(event.bytes) B").monospaced()
                        if session.inspection != .off {
                            Button { requestFlow = id; requests = true } label: {
                                Image(systemName: "list.bullet.rectangle")
                            }.buttonStyle(.borderless).help("Show requests on this connection")
                                .accessibilityLabel("Show requests for TCP \(id.uuidString.prefix(6))")
                        }
                    }
                }.font(.callout.monospacedDigit()).textSelection(.enabled)
                    .contextMenu {
                        if let address = event.source, event.kind != .ruleAdded, event.kind != .ruleRemoved {
                            denySourceButton(address)
                        }
                    }
            }
            .portPilotSurface(panel: true)
        }
    }

    private func rules(_ sample: RelaySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Admission · \(session.accessPolicy.displayName)").font(.headline)
            Text("Deny incoming sources until this listener stops. Removing a rule restores the original admission check. Blocking loopback can disconnect every local client. The alert list is separate.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Source IP or CIDR", text: $source).textFieldStyle(.roundedBorder)
                Button("Deny…") { confirmation = .deny }.disabled(source.isEmpty)
            }
            List(sample.deniedSources, id: \.self) { value in
                HStack {
                    Text(value).monospaced()
                    Spacer()
                    Button("Remove") { apply(.allowSource(value)) }.buttonStyle(.bordered)
                        .accessibilityLabel("Remove deny rule for \(value)")
                }
            }
            .portPilotSurface(panel: true)
        }
    }

    private var sharing: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Read-only listener summary", systemImage: "lock").font(.headline)
            Text("Share policy, connection and byte counts, the last 24 event types and HTTP request and error counts. Addresses, URLs, headers, bodies and process names stay out of this tool.")
            Text("Programs running under your Mac account can read this share. An MCP host may send results to a remote model. Switching listeners or closing Network ends access. Copies already read can remain with the host.")
                .foregroundStyle(.secondary)
            if let grant {
                Text("Shared until \(grant.expires.formatted(date: .omitted, time: .standard))").foregroundStyle(.orange)
                Text("portpilot network-mcp --grant \(grant.id.uuidString)")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Button("Revoke access") { grant.revoke(); self.grant = nil }
            } else {
                Button("Share for 10 minutes") {
                    do { grant = try NetworkGrant(manager: .shared, session: session.id) }
                    catch { failure = error.localizedDescription }
                }
            }
            Spacer()
        }
    }

    private func openTerminal(_ route: AgentRoute) {
        guard TCPProxyManager.shared.networkSnapshot(id: session.id)?.policy == .forwarding,
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            failure = "The listener or Terminal is unavailable."
            return
        }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("PortPilot-\(UUID().uuidString)")
        let command = folder.appendingPathComponent("PortPilot.command")
        // The script contains only fixed literals and a validated port number.
        let script = "#!/bin/sh\n/bin/unlink \"$0\"\n/bin/rmdir \"$(/usr/bin/dirname \"$0\")\"\nexec \(route.launchPrefix) /bin/zsh -l\n"
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            guard files.createFile(atPath: command.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700])
            else { throw CocoaError(.fileWriteUnknown) }
            NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { failure = error.localizedDescription } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                unlink(command.path)
                rmdir(folder.path)
            }
        } catch {
            rmdir(folder.path)
            failure = error.localizedDescription
        }
    }
}

private extension RelayEvent.Kind {
    var title: String {
        switch self {
        case .targetReady: return "Target connected"
        case .accessDenied: return "Outside allowlist"
        case .sourceDenied: return "Source denied"
        case .limitReached: return "Limit reached"
        case .policyDenied: return "Listener denied"
        case .ruleAdded: return "Source rule added"
        case .ruleRemoved: return "Rule removed"
        case .sitesChanged: return "Site rules changed"
        case .siteDenied: return "Site blocked"
        case .unsupportedTunnel: return "Unsupported tunnel refused"
        default: return rawValue.capitalized
        }
    }
}
