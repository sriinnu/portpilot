import SwiftUI

private struct ProcessRow: Identifiable {
    let subject: FilterSubject
    let name: String
    var id: FilterSubject { subject }
    var label: String { "\(name) · PID \(String(subject.pid))" }

    @MainActor static func snapshot(_ viewModel: PortViewModel, query: String = "", active: [FilterSubject] = []) -> [Self] {
        var seen = Set<Int>()
        var items: [ProcessRow] = []
        func add(_ pid: Int, _ name: String, _ token: String?) {
            guard pid > 1, pid != getpid(), let token, seen.insert(pid).inserted else { return }
            items.append(ProcessRow(subject: FilterSubject(pid: pid, token: token), name: name))
        }
        for item in viewModel.allConnections { add(item.pid, item.processName, item.processIdentityToken) }
        for port in viewModel.ports { add(port.pid, port.command, port.processIdentityToken) }
        for subject in active where !items.contains(where: { $0.subject == subject }) {
            items.append(ProcessRow(subject: subject, name: "Outside current snapshot"))
        }
        return items.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }
            .sorted { $0.subject.pid < $1.subject.pid }
    }
}

/// Keep setup separate from live receipts. Reading the preference never enables the filter.
private struct FilterSetup: View {
    @ObservedObject var client: FilterClient
    @State private var enable = false
    @State private var settingsFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Mac filter", systemImage: "shield").font(.headline)
                Text(client.setup.rawValue).foregroundStyle(.secondary)
                Spacer()
                Button("Check status") { Task { await client.inspect() } }.disabled(client.pending)
                if client.setup == .enabled {
                    Button("Connect") { client.connect() }.buttonStyle(.borderedProminent).disabled(client.pending)
                } else if client.setup != .incompatible {
                    Button("Enable filter…") { enable = true }.buttonStyle(.borderedProminent).disabled(client.pending)
                }
            }
            Text(client.status).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: 12) {
                if client.pending { ProgressView().controlSize(.small) }
                Button("Open extension settings…") {
                    let pane: String
                    if #available(macOS 15, *) { pane = "com.apple.LoginItems-Settings.extension" }
                    else { pane = "com.apple.settings.PrivacySecurity.extension" }
                    settingsFailed = !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + pane)!)
                }
                if client.setup == .enabled {
                    Button("Request activation again…") { enable = true }.disabled(client.pending)
                }
            }
            if settingsFailed { Text("Search System Settings for Network Extensions.").foregroundStyle(.secondary) }
        }
        .padding(14).background(Theme.Surface.chromeTint, in: RoundedRectangle(cornerRadius: 12))
        .task {
            if client.setup == .unknown { await client.inspect() }
        }
        .confirmationDialog("Enable the Mac network filter?", isPresented: $enable, titleVisibility: .visible) {
            Button("Request macOS approval") { client.activate() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The extension can inspect new connections across this Mac. macOS may ask you to approve the extension and the network filter separately. Enabling alone adds no block rules.")
        }
    }
}

struct SystemSiteControls: View {
    @ObservedObject var viewModel: PortViewModel
    var openFirewall: (() -> Void)? = nil
    @ObservedObject private var client = FilterClient.siteSession
    @State private var disconnecting = false
    @State private var choosing = false
    @State private var query = ""

    private var target: String {
        guard let subject = client.siteSubject else { return "All my apps" }
        return ProcessRow.snapshot(viewModel).first(where: { $0.subject == subject })?.label ?? "PID \(String(subject.pid))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if client.connected {
                HStack {
                    Button("\(target)…") { query = ""; choosing = true }.lineLimit(1).help(target)
                        .accessibilityLabel("Choose site policy scope").accessibilityValue(target)
                    Text(client.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if openFirewall == nil {
                        Button("Disconnect…") { disconnecting = true }
                            .confirmationDialog("Disconnect and release all site rules?", isPresented: $disconnecting,
                                                titleVisibility: .visible) {
                                Button("Disconnect", role: .destructive) {
                                    client.disconnect("Disconnected. The system extension stays installed.")
                                }
                            }
                    }
                }.disabled(client.pending)
            } else if let openFirewall {
                HStack {
                    Text(client.status).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Firewall", action: openFirewall)
                }
            } else {
                FilterSetup(client: client)
            }
            if let refusal = client.refusal { NetworkNotice(message: refusal) }
            Text("Only new outbound sockets with a visible hostname are checked. Account blocks apply first. A process policy ends when that process exits. Existing connections stay open.")
            if client.connected && !client.subjectAvailable {
                NetworkNotice(message: "This process is unavailable or has changed. Choose a running process or All my apps.")
            } else if client.connected {
                SiteRuleEditor(sites: client.sites, scope: target, route: false, pending: client.pending) {
                    client.send(site: $0)
                }.id(client.siteSubject)
            } else {
                HStack {
                    Text("No Mac site rules confirmed").font(.headline)
                    Spacer()
                    OfflineProfilesButton()
                }
                Text("Saved profiles apply only after you load them on a connected filter or route.")
                    .foregroundStyle(.secondary)
                SiteRuleLab()
            }
            Spacer(minLength: 0)
        }
        .themedSheet(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Choose a site policy scope").font(.title2.bold())
                    Spacer()
                    Button("Cancel") { choosing = false }.keyboardShortcut(.cancelAction)
                }
                Text("A process rule applies to one running process you own. Helpers and future launches have separate identities. Up to \(AccountSiteFirewall.processLimit) processes can have rules.")
                Button(client.accountActive ? "All my apps · Active" : "All my apps") {
                    client.selectSiteTarget(nil)
                    choosing = false
                }.disabled(client.pending)
                NetworkSearchField(label: "Process name or PID", text: $query)
                if viewModel.allConnectionsError != nil { NetworkNotice(message: "The last connection snapshot is stale.") }
                let rows = ProcessRow.snapshot(viewModel, query: query, active: client.siteSubjects)
                List(rows) { row in
                    HStack {
                        Text(row.label).lineLimit(1)
                        Spacer()
                        if client.siteSubjects.contains(row.subject) { Text("Active").foregroundStyle(.secondary) }
                        Button("Choose") { client.selectSiteTarget(row.subject); choosing = false }
                            .buttonStyle(.bordered).disabled(client.pending)
                            .accessibilityLabel("Choose \(row.label)")
                    }
                }.portPilotSurface(panel: true).overlay {
                    if rows.isEmpty { ProcessListStatus(viewModel: viewModel, filtered: !query.isEmpty) }
                }
            }.padding(20).frame(width: 520, height: 445)
        }
        .task {
            if openFirewall != nil, client.setup == .unknown { await client.inspect() }
            while !Task.isCancelled {
                if client.connected { client.send() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}

private struct ProcessListStatus: View {
    @ObservedObject var viewModel: PortViewModel
    let filtered: Bool

    var body: some View {
        if viewModel.isLoadingAllConnections || viewModel.isLoading {
            ProgressView("Refreshing processes…")
        } else if viewModel.allConnectionsError != nil {
            Text("Connection refresh failed. Refresh in Network to retry.")
        } else if filtered {
            Text("No processes match this search.")
        } else {
            Text("No processes with a start identity in the current snapshots.")
        }
    }
}

struct FilterControls: View {
    @ObservedObject var viewModel: PortViewModel
    @StateObject private var client = FilterClient(.process)
    @State private var disabling = false
    @State private var query = ""
    @State private var network = ""
    @State private var port = ""
    @Environment(\.dismiss) private var dismiss

    private var scope: DestinationScope {
        let value = network.trimmingCharacters(in: .whitespacesAndNewlines)
        return DestinationScope(network: value.isEmpty ? nil : value, port: port.isEmpty ? nil : Int(port) ?? 0)
    }

    private func send(_ rule: ProcessRule, to process: FilterSubject) {
        guard scope.valid, viewModel.allConnectionsError == nil else { return }
        client.send(FilterCommand(subject: process, rule: rule, scope: scope))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Process policies", systemImage: "network").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Applies to new outbound socket flows from a matching process you own. Existing connections, helper processes and unattributed traffic are unaffected. Payloads stay private.")
            Text("Pause holds up to 64 flows across rules for 30 seconds. Excess flows are allowed. Blocking drops new and held flows for 5 minutes. Closing this panel releases these rules and holds. Site firewall policies stay active.")
                .font(.callout).foregroundStyle(.secondary)
            if !client.connected { FilterSetup(client: client) }
            HStack {
                Button("Disable filter…") { disabling = true }
                    .confirmationDialog("Disable the macOS filter?", isPresented: $disabling, titleVisibility: .visible) {
                        Button("Disable filter", role: .destructive) { client.configure(enable: false) }
                    } message: {
                        Text("This releases process policies and all macOS site rules. Site rules on agent routes stay active.")
                    }
                if client.connected { Text(client.status).font(.callout).lineLimit(2).help(client.status) }
            }.disabled(client.pending)
            if let refusal = client.refusal { NetworkNotice(message: refusal) }
            if !client.receipts.isEmpty {
                ScrollView {
                    ForEach(client.receipts) { row in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("PID \(String(row.id)) · \(row.rule.rawValue) · \(row.secondsLeft)s").bold()
                                Text("\(row.scope.network ?? "All IPs") · \(row.scope.port.map(String.init) ?? "All ports")")
                                    .font(.caption.monospaced()).lineLimit(1)
                            }
                            Spacer()
                            Text("\(row.held) held · \(row.dropped) dropped · \(row.overflowAllowed) overflow allowed")
                            Button("Release") { client.send(FilterCommand(subject: row.subject, rule: .allow)) }
                                .accessibilityLabel("Release \(row.rule.rawValue) for PID \(String(row.id))")
                        }.monospacedDigit().disabled(client.pending)
                    }
                }.frame(maxHeight: 90)
            }
            HStack {
                NetworkSearchField(label: "Process name or PID", text: $query)
                Button("Refresh") { viewModel.refreshAllConnections(); viewModel.refreshPorts() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(viewModel.isLoadingAllConnections || viewModel.isLoading)
            }
            HStack(alignment: .bottom, spacing: 12) {
                NetworkFormField(title: "Destination IP or CIDR", prompt: "Any address", text: $network)
                NetworkFormField(title: "Destination port", prompt: "Any port", text: $port)
                    .frame(maxWidth: 145)
                Button("Reset") { network = ""; port = "" }
                    .controlSize(.large)
                    .disabled(network.isEmpty && port.isEmpty).accessibilityLabel("Reset destination to all IPs and ports")
            }
            if scope.valid {
                Text("One rule per process. A scoped rule skips flows missing the required endpoint. Release a rule to change its scope.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                NetworkNotice(message: "Use an IP or nonzero CIDR prefix and a port from 1 to 65535, or leave either field empty.")
            }
            if viewModel.allConnectionsError != nil {
                NetworkNotice(message: "Connection snapshot stale. Refresh before applying rules. You can still release an active rule.")
            }
            let rows = ProcessRow.snapshot(viewModel, query: query)
            List(rows) { item in
                HStack {
                    Text(item.name).lineLimit(1)
                    Text("PID \(String(item.subject.pid))").foregroundStyle(.secondary)
                    Spacer()
                    Button("Pause new") { send(.pause, to: item.subject) }
                        .accessibilityLabel("Pause new connections for \(item.label)")
                        .accessibilityHint("Holds matching flows for up to 30 seconds.")
                    Button("Block new", role: .destructive) { send(.block, to: item.subject) }
                        .accessibilityLabel("Block new connections for \(item.label)")
                        .accessibilityHint("Drops held and new matching flows for five minutes.")
                }.buttonStyle(.bordered)
                    .disabled(!scope.valid || !client.connected || client.pending || viewModel.allConnectionsError != nil)
            }.portPilotSurface(panel: true).overlay {
                if rows.isEmpty { ProcessListStatus(viewModel: viewModel, filtered: !query.isEmpty) }
            }
        }
        .padding(20).frame(width: 760, height: 645)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if client.connected && !Task.isCancelled { client.send() }
            }
        }
        .onDisappear { client.disconnect("Closed") }
    }
}
