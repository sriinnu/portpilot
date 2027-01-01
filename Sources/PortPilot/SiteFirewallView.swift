import SwiftUI

struct SiteFirewallPanel: View {
    @ObservedObject var viewModel: PortViewModel
    let choose: (UUID?) -> Void
    let embedded: Bool
    let openFirewall: (() -> Void)?
    #if PORTPILOT_NETWORK_FILTER
    @State private var processes = false
    #endif
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var creating = false

    init(viewModel: PortViewModel, selected: UUID?, embedded: Bool = false,
         openFirewall: (() -> Void)? = nil, choose: @escaping (UUID?) -> Void) {
        self.viewModel = viewModel
        self.choose = choose
        self.embedded = embedded
        self.openFirewall = openFirewall
        // A missing route must never silently select the wider Mac scope.
        #if PORTPILOT_NETWORK_FILTER
        _selection = State(initialValue: selected)
        #else
        _selection = State(initialValue: selected ?? viewModel.proxySessions.first { $0.agentRoute != nil }?.id)
        #endif
    }

    var body: some View {
        let routes = viewModel.proxySessions.filter { $0.agentRoute != nil }
        let quickProxy = viewModel.proxySessions.contains { $0.id == selection && $0.agentRoute == nil }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(openFirewall == nil ? "Firewall" : "Rules").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                #if PORTPILOT_NETWORK_FILTER
                Button { processes = true } label: { Label("Process policies", systemImage: "app.badge") }
                    .themedSheet(isPresented: $processes) { FilterControls(viewModel: viewModel) }
                #endif
                if !embedded { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            if openFirewall != nil {
                Text("Choose where the rules apply. See site rules, temporary exceptions and recorded decisions for that scope.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Picker("Apply to", selection: $selection) {
                    #if PORTPILOT_NETWORK_FILTER
                    Text("Mac site policies").tag(UUID?.none)
                    #else
                    Text("Choose an agent route").tag(UUID?.none)
                    #endif
                    ForEach(routes) { route in
                        Text("\(route.agentRoute?.name ?? "Route") · port \(String(route.listenPort))").tag(Optional(route.id))
                    }
                    if let selection, !routes.contains(where: { $0.id == selection }) {
                        Text(quickProxy ? "Quick Proxy" : "Route ended").tag(Optional(selection))
                    }
                }
                Button("New route…") { creating = true }
            }
            Divider()
            if let selection {
                if let route = routes.first(where: { $0.id == selection }) {
                    RouteSiteControls(session: route).id(route.id)
                } else if quickProxy {
                    Text("Quick Proxy forwards to a fixed target. Choose a Terminal route to filter sites by hostname.")
                } else {
                    Text("This route ended. Choose another scope to manage site rules.")
                }
            } else {
                #if PORTPILOT_NETWORK_FILTER
                SystemSiteControls(viewModel: viewModel, openFirewall: openFirewall)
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
        .padding(20)
        .frame(width: embedded ? nil : 810, height: embedded ? nil : 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: selection) { choose($0) }
        .themedSheet(isPresented: $creating) {
            NewAgentRoute { session in
                viewModel.proxySessions.append(session)
                selection = session.id
                creating = false
            }
        }
    }
}

/// Run the same matcher in memory, without connecting to a provider or recording a decision.
struct SiteRuleLab: View {
    @State private var rule = "example.test"
    @State private var destination = "www.example.test"
    @State private var includeChildren = false

    private var trial: Bool? {
        var policy = SiteFirewall()
        guard policy.apply(.block(host: rule.trimmingCharacters(in: .whitespacesAndNewlines), subdomains: includeChildren)),
              let host = SiteFirewall.hostname(destination.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return policy.blocks(host, rejectUnnamed: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Test a block rule", systemImage: "checkmark.shield").font(.headline)
                Spacer()
                Text("Preview only · no traffic changed").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                NetworkFormField(title: "Hostname to block", prompt: "example.test", text: $rule)
                NetworkFormField(title: "Destination to test", prompt: "www.example.test", text: $destination)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Toggle("Include subdomains", isOn: $includeChildren).toggleStyle(.checkbox)
                Spacer(minLength: 0)
                if let trial {
                    Label(trial ? "Would block" : "Would allow", systemImage: trial ? "xmark.shield" : "checkmark.shield")
                        .font(.callout.weight(.medium))
                } else {
                    Text("Enter hostnames without a URL, port or path.").font(.callout)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14).background(Theme.Surface.chromeTint, in: RoundedRectangle(cornerRadius: 12))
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
            if let failure { NetworkNotice(message: failure) }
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
            Picker("Site policy section", selection: $tab) {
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
        .themedSheet(isPresented: $showingProfiles) {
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
        NetworkFormField(title: "Site hostname", prompt: "api.example.test", text: $input)
            .accessibilityHint("Enter a hostname without a scheme, port or path.")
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
            let hint = "Enter an ASCII or Punycode hostname without a scheme, port, path or wildcard."
            if input.isEmpty { Text(hint).foregroundStyle(.secondary) }
            else { NetworkNotice(message: hint) }
        }
    }

    private var ruleIssue: String? {
        if let name, let existing = sites.rules.first(where: { $0.host == name }) {
            return existing.subdomains ? "A rule already covers this host and its subdomains." : "An exact rule for this host already exists."
        }
        if sites.rules.count >= SiteFirewall.limit {
            return "This policy has \(SiteFirewall.limit) rules. Remove a rule before adding another."
        }
        return nil
    }

    private func reviewRule() {
        guard let name, !pending, ruleIssue == nil else { return }
        let allow = mode == .allow
        var message = name + (subdomains ? " and its subdomains." : " only.")
        if allow { message += " All other named destinations outside the list and its temporary exceptions will be blocked." }
        if route && !sites.active { message += " Plain HTTP, IP targets and unsupported handshakes will be refused." }
        message += " Existing connections stay open."
        confirmation = Confirmation(title: allow ? "Allow listed sites" : "Block site", message: message,
            change: allow ? .allow(host: name, subdomains: subdomains) : .block(host: name, subdomains: subdomains))
    }

    @ViewBuilder private var ruleControls: some View {
        field.onSubmit(reviewRule)
        HStack(spacing: 12) {
            Picker("Match", selection: $subdomains) {
                Text("Exact host").tag(false)
                Text("Include subdomains").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer(minLength: 0)
            Button(mode == .block ? "Block…" : "Allow…", action: reviewRule)
                .buttonStyle(.borderedProminent)
                .disabled(pending || name == nil || ruleIssue != nil)
        }
        feedback(issue: ruleIssue)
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
                    .accessibilityLabel("Remove rule for \(rule.host)")
                    .accessibilityHint("Opens a confirmation.")
            }.padding(.vertical, 3)
        }
        .portPilotSurface(panel: true).overlay {
            if !sites.active {
                VStack(spacing: 5) {
                    Text(mode == .allow ? "Only listed names will pass" : "Block individual sites").font(.headline)
                    Text("Add the first rule to start, or apply a saved profile.")
                }.foregroundStyle(.secondary)
            }
        }
    }

    private func reviewException() {
        let now = SiteFirewall.now
        guard let name, sites.active, !pending,
              sites.permits.filter({ $0.deadline > now }).count < SiteFirewall.permitLimit,
              sites.decision(for: name, now: now).outcome == .blocked else { return }
        confirmation = Confirmation(title: "Allow temporarily",
            message: "Let \(name) through this policy for \(minutes) minutes. Other policies still apply. Connections opened during this window can stay open afterwards.",
            change: .permit(host: name, minutes: minutes))
    }

    @ViewBuilder private func exceptionControls(now: TimeInterval) -> some View {
        let permits = sites.permits.filter { $0.deadline > now }
        let full = permits.count >= SiteFirewall.permitLimit
        let blocked = name.map { sites.decision(for: $0, now: now).outcome == .blocked } == true
        field.onSubmit(reviewException)
        HStack(spacing: 12) {
            Picker("Duration", selection: $minutes) {
                ForEach([5, 15, 60], id: \.self) { Text("\($0) min") }
            }.frame(width: 135)
            Spacer(minLength: 0)
            Button("Allow temporarily…", action: reviewException)
                .buttonStyle(.borderedProminent)
                .disabled(pending || !sites.active || full || !blocked)
        }
        if !sites.active { Text("Apply a policy before adding exceptions.") }
        else { feedback(issue: full ? "All \(SiteFirewall.permitLimit) exceptions are in use. Revoke one or wait for expiry." : nil) }
        List(permits) { permit in
            HStack {
                Text(permit.host).font(.body.monospaced()).lineLimit(1).help(permit.host)
                Spacer()
                let seconds = Int(ceil(permit.deadline - now))
                Text(String(format: "%d:%02d left", seconds / 60, seconds % 60)).monospacedDigit()
                    .accessibilityLabel("\(seconds / 60) minutes and \(seconds % 60) seconds remaining for \(permit.host)")
                Button("Revoke") { send(.revoke(host: permit.host)) }.buttonStyle(.bordered).disabled(pending)
                    .accessibilityLabel("Revoke exception for \(permit.host)")
            }.padding(.vertical, 4)
        }
        .portPilotSurface(panel: true).overlay {
            if permits.isEmpty {
                Text("Enter one hostname currently blocked by this policy. Exceptions never cover subdomains.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 430)
            }
        }
    }

    // A duplicate or full list prevents edits, but the current decision may
    // still be affected by an exception. Keep that preview visible.
    private func feedback(issue: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let issue { NetworkNotice(message: issue) }
            if issue == nil || name != nil { preview }
        }
    }

    @ViewBuilder private var decisions: some View {
        Toggle("Record decisions in memory", isOn: Binding(get: { sites.recording }, set: { send(.recordDecisions($0)) }))
            .disabled(!sites.active || pending)
            .accessibilityHint("Turning off recording clears this policy’s history.")
        Text("Keeps the latest \(SiteFirewall.historyLimit) checks with configured names only. Turning this off clears them. An allow here can still be blocked elsewhere.")
            .font(.callout).foregroundStyle(.secondary)
        if sites.recording {
            SiteDecisionList(history: sites.history)
        } else {
            Text(sites.active ? "Recording is off. Turn it on to see future checks." : "Apply a policy to start recording decisions.")
                .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.secondary)
        }
    }
}

struct SiteDecisionList: View {
    let history: [SiteFirewall.Decision]
    @State private var search = SiteDecisionSearch()
    @State private var selectedID: SiteFirewall.Decision.ID?

    var body: some View {
        let rows = search.results(in: history)
        VStack(spacing: 8) {
            HStack {
                Picker("Outcome", selection: $search.outcome) {
                    Text("Any outcome").tag(SiteFirewall.Decision.Outcome?.none)
                    ForEach(SiteFirewall.Decision.Outcome.allCases, id: \.self) { outcome in
                        Text(outcome.rawValue.capitalized).tag(Optional(outcome))
                    }
                }.labelsHidden().fixedSize()
                NetworkSearchField(label: "Rule or exception name", text: $search.query)
                Text("\(rows.count) of \(history.count)").monospacedDigit()
                    .accessibilityLabel("\(rows.count) of \(history.count) recorded decisions")
                Button("Reset") { search = SiteDecisionSearch() }
                    .disabled(search == SiteDecisionSearch()).accessibilityLabel("Reset decision filters")
            }
            List(rows, selection: $selectedID) { row in
                let denied = row.outcome == .blocked || row.outcome == .refused
                let name = row.rule ?? (row.outcome == .refused || row.outcome == .skipped ? "No usable name" : "No matching rule")
                HStack {
                    Text(row.date, format: .dateTime.hour().minute().second()).monospacedDigit().foregroundStyle(.secondary)
                    Label(row.outcome.rawValue.capitalized, systemImage: denied ? "nosign" : row.outcome == .exception ? "clock" :
                            row.outcome == .skipped ? "minus.circle" : "checkmark.circle")
                        .frame(width: 112, alignment: .leading)
                    Text(name).font(.body.monospaced()).lineLimit(2).help(name).textSelection(.enabled)
                        .accessibilityLabel(Text(verbatim: name))
                }.accessibilityElement(children: .combine)
            }
            .portPilotSurface(panel: true).overlay {
                if history.isEmpty {
                    Text("Recording is on. Waiting for the first check.")
                } else if rows.isEmpty {
                    Text("No recorded decisions match these filters.")
                }
            }
        }
    }
}
