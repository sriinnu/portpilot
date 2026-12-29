import SwiftUI

struct SiteFirewallPanel: View {
    @ObservedObject var viewModel: PortViewModel
    let choose: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var creating = false

    init(viewModel: PortViewModel, selected: UUID?, choose: @escaping (UUID) -> Void) {
        self.viewModel = viewModel
        self.choose = choose
        let routes = viewModel.proxySessions.filter { $0.agentRoute != nil }
        let current = routes.first { $0.id == selected }
        #if PORTPILOT_NETWORK_FILTER
        _selection = State(initialValue: current?.id)
        #else
        _selection = State(initialValue: current?.id ?? routes.first?.id)
        #endif
    }

    var body: some View {
        let routes = viewModel.proxySessions.filter { $0.agentRoute != nil }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Site firewall", systemImage: "shield.lefthalf.filled").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("Apply to", selection: $selection) {
                    #if PORTPILOT_NETWORK_FILTER
                    Text("My apps · macOS filter").tag(UUID?.none)
                    #else
                    Text("Choose an agent route").tag(UUID?.none)
                    #endif
                    ForEach(routes) { route in
                        Text("\(route.agentRoute?.name ?? "Route") · port \(String(route.listenPort))").tag(Optional(route.id))
                    }
                    if let selection, !routes.contains(where: { $0.id == selection }) {
                        Text("Route ended").tag(Optional(selection))
                    }
                }
                Button("New agent route…") { creating = true }
            }
            Divider()
            if let selection {
                if let route = routes.first(where: { $0.id == selection }) {
                    RouteSiteControls(session: route).id(route.id)
                } else {
                    Text("This route ended. Its site rules have been removed.")
                }
            } else {
                #if PORTPILOT_NETWORK_FILTER
                SystemSiteControls(viewModel: viewModel)
                #else
                VStack(spacing: 12) {
                    Image(systemName: "shield.lefthalf.filled").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("Block sites on an agent route").font(.title3.bold())
                    Text("Choose or create a route to a trusted local HTTP CONNECT or SOCKS5 gateway. Only clients using that route are covered.")
                    Text("Blocking across your Mac account requires the approved network filter build.")
                        .font(.callout).foregroundStyle(.secondary)
                    OfflineProfilesButton()
                }.multilineTextAlignment(.center).frame(maxWidth: 450).frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            }
            Spacer(minLength: 0)
        }
        .padding(22).frame(width: 790, height: 600)
        .sheet(isPresented: $creating) {
            NewAgentRoute { session in
                viewModel.proxySessions.append(session)
                selection = session.id
                choose(session.id)
                creating = false
            }
        }
    }
}

private struct RouteSiteControls: View {
    let session: ProxySession
    @State private var sites: SiteFirewall?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let method = session.agentRoute?.gateway == .socks5 ? "unauthenticated SOCKS5 CONNECT" : "HTTP CONNECT"
            Text("Rules apply to new tunnels on this route. While a rule is active, clients must send a hostname using \(method). PortPilot refuses plain HTTP, IP targets and unsupported handshakes.")
                .fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(.orange) }
            if let sites {
                SiteRuleEditor(sites: sites, scope: "\(session.agentRoute?.name ?? "Route") · port \(String(session.listenPort))",
                               route: true, pending: false) { change in
                    do {
                        try TCPProxyManager.shared.apply(.site(change), to: session.id)
                        failure = nil
                        refresh()
                    } catch { failure = error.localizedDescription }
                }
            } else {
                Text("Waiting for an active route…").foregroundStyle(.secondary)
            }
        }
        .task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func refresh() {
        sites = TCPProxyManager.shared.getSession(id: session.id)?.isActive == true
            ? TCPProxyManager.shared.networkSnapshot(id: session.id)?.sites : nil
    }
}

struct SiteRuleEditor: View {
    let sites: SiteFirewall
    let scope: String
    let route: Bool
    let pending: Bool
    let send: (SiteFirewall.Change) -> Void
    @State private var input = ""
    @State private var subdomains = false
    @State private var draftMode = SitePolicy.Mode.block
    @State private var tab = Tab.rules
    @State private var minutes = 5
    @State private var showingProfiles = false
    @State private var confirmation: Confirmation?

    private enum Tab: String, CaseIterable {
        case rules = "Rules", exceptions = "Exceptions", decisions = "Decisions"
    }

    private struct Confirmation {
        let title: String
        let message: String
        let change: SiteFirewall.Change
    }

    private var mode: SitePolicy.Mode { sites.active ? sites.policy.mode : draftMode }
    private var name: String? { SiteFirewall.hostname(input.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if sites.active {
                    Label(mode == .allow ? "Only listed sites allowed" : "Listed sites blocked", systemImage: "shield.fill")
                        .font(.headline)
                } else {
                    Picker("Policy", selection: $draftMode) {
                        Text("Block listed").tag(SitePolicy.Mode.block)
                        Text("Allow only listed").tag(SitePolicy.Mode.allow)
                    }.frame(width: 215).disabled(pending)
                }
                Text(sites.active ? "\(sites.rules.count) / \(SiteFirewall.limit) · \(sites.blocked) blocked" : "No active rules")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if sites.active {
                    Button("Clear policy…") {
                        confirmation = Confirmation(title: "Clear policy", message: "Remove all rules, exceptions and decision history from this scope. Saved profiles stay on disk.", change: .clear)
                    }.disabled(pending)
                }
                Button("Profiles…") { showingProfiles = true }.disabled(pending)
            }
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            switch tab {
            case .rules: ruleControls
            case .exceptions:
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(alignment: .leading, spacing: 12) { exceptionControls(now: SiteFirewall.now) }
                }
            case .decisions: decisions
            }
            HStack {
                Text(route ? "Other routes and direct traffic are unaffected." : "Closing this sheet keeps rules active until release or disconnect.")
                Spacer()
                Text(route ? "Unsupported tunnels refused · \(sites.unnamed)" : "Flows without a name skipped · \(sites.unnamed)")
                    .monospacedDigit()
            }.font(.callout).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingProfiles) {
            SiteProfilesView(scope: scope, route: route, policy: sites.policy, pending: pending) { value in
                send(.replace(value))
                tab = .rules
                input = ""
            }
        }
        .confirmationDialog("\(confirmation?.title ?? "Change policy") on \(scope)?",
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            titleVisibility: .visible, presenting: confirmation) { action in
            Button(action.title, role: .destructive) {
                send(action.change)
                input = ""
            }.disabled(pending)
        } message: { action in
            Text(action.message)
        }
    }

    private var field: some View {
        TextField("api.example.test", text: $input).textFieldStyle(.roundedBorder)
            .accessibilityLabel("Hostname")
    }

    @ViewBuilder private var preview: some View {
        if let name {
            let result = sites.decision(for: name)
            if sites.active {
                let reason = result.rule.map { " · \($0)" } ?? " · no matching rule"
                let label = result.outcome == .exception ? "Temporarily allowed" : (result.outcome == .blocked ? "Blocked" : "Allowed")
                Label(label + reason, systemImage: result.outcome == .blocked ? "shield.fill" : "checkmark.shield")
                    .lineLimit(1).help(label + reason)
            } else {
                Text(mode == .allow ? "Every other named destination will be blocked." : "Only matching names will be blocked.")
            }
        } else {
            Text("Enter an ASCII or Punycode hostname without a scheme, port, path or wildcard.")
                .foregroundStyle(input.isEmpty ? Color.secondary : .orange)
        }
    }

    @ViewBuilder private var ruleControls: some View {
        HStack {
            field
            Picker("Match", selection: $subdomains) {
                Text("Exact host").tag(false)
                Text("Include subdomains").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Button(mode == .block ? "Block…" : "Allow…") {
                guard let name else { return }
                let allow = mode == .allow
                var message = name + (subdomains ? " and its subdomains." : " only.")
                if allow { message += " All other named destinations outside the list and its temporary exceptions will be blocked." }
                if route && !sites.active { message += " Plain HTTP, IP targets and unsupported handshakes will be refused." }
                message += " Existing connections stay open."
                confirmation = Confirmation(title: allow ? "Allow listed sites" : "Block site", message: message,
                    change: allow ? .allow(host: name, subdomains: subdomains) : .block(host: name, subdomains: subdomains))
            }.disabled(pending || name == nil || sites.rules.count >= SiteFirewall.limit || sites.rules.contains { $0.host == name })
        }
        preview
        List(sites.rules) { rule in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.host).font(.body.monospaced()).textSelection(.enabled).lineLimit(2).help(rule.host)
                    Text(rule.subdomains ? "Host and subdomains" : "Exact host").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(sites.hits[rule.host, default: 0]) \(mode == .block ? "blocked" : "allowed")").monospacedDigit()
                Button("Remove…") {
                    let last = sites.rules.count == 1
                    confirmation = Confirmation(title: "Remove rule", message: last
                        ? "Removing \(rule.host) turns off this entire site policy and clears exceptions and history."
                        : "Remove \(rule.host) from this policy. Other rules still apply.", change: .remove(host: rule.host))
                }.buttonStyle(.bordered).disabled(pending)
            }.padding(.vertical, 3)
        }.overlay {
            if !sites.active {
                VStack(spacing: 5) {
                    Text(mode == .allow ? "Only listed names will pass" : "Block individual sites").font(.headline)
                    Text("Add the first rule to start, or apply a saved profile.")
                }.foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func exceptionControls(now: TimeInterval) -> some View {
        let permits = sites.permits.filter { $0.deadline > now }
        HStack {
            field
            Picker("Duration", selection: $minutes) {
                ForEach([5, 15, 60], id: \.self) { Text("\($0) min") }
            }.frame(width: 135)
            Button("Allow temporarily…") {
                guard let name else { return }
                confirmation = Confirmation(title: "Allow temporarily",
                    message: "Let \(name) through this policy for \(minutes) minutes. Other policies still apply. Connections opened during this window can stay open afterwards.",
                    change: .permit(host: name, minutes: minutes))
            }.disabled(pending || !sites.active || permits.count >= SiteFirewall.permitLimit ||
                       name.map { sites.decision(for: $0).outcome == .blocked } != true)
        }
        preview
        List(permits) { permit in
            HStack {
                Text(permit.host).font(.body.monospaced()).lineLimit(1).help(permit.host)
                Spacer()
                let seconds = Int(ceil(permit.deadline - now))
                Text(String(format: "%d:%02d left", seconds / 60, seconds % 60)).monospacedDigit()
                Button("Revoke") { send(.revoke(host: permit.host)) }.buttonStyle(.bordered).disabled(pending)
            }.padding(.vertical, 4)
        }.overlay {
            if permits.isEmpty {
                Text("Enter one hostname currently blocked by this policy. Exceptions never cover subdomains.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 430)
            }
        }
    }

    @ViewBuilder private var decisions: some View {
        Toggle("Record decisions in memory", isOn: Binding(get: { sites.recording }, set: { send(.recordDecisions($0)) }))
            .disabled(!sites.active || pending)
        Text("Keeps the latest \(SiteFirewall.historyLimit) checks with configured names only. Turning this off clears them. An allow here can still be blocked elsewhere.")
            .font(.callout).foregroundStyle(.secondary)
        List(sites.history.reversed()) { row in
            HStack {
                Text(row.date, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                let denied = row.outcome == .blocked || row.outcome == .refused
                Label(row.outcome.rawValue.capitalized, systemImage: denied ? "nosign" : row.outcome == .exception ? "clock" :
                        row.outcome == .skipped ? "minus.circle" : "checkmark.circle")
                    .frame(width: 112, alignment: .leading)
                Text(row.rule ?? (row.outcome == .refused || row.outcome == .skipped ? "No usable name" : "No matching rule"))
                    .font(.body.monospaced()).lineLimit(1)
            }
        }.overlay {
            if sites.history.isEmpty {
                Text(sites.active ? "No decisions recorded" : "Apply a policy to start recording decisions.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
