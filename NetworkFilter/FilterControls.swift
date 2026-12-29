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

struct SystemSiteControls: View {
    @ObservedObject var viewModel: PortViewModel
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
            HStack {
                if client.connected {
                    Button("\(target)…") { query = ""; choosing = true }.lineLimit(1).help(target)
                    Button("Disconnect…") { disconnecting = true }
                        .confirmationDialog("Disconnect and release all site rules?", isPresented: $disconnecting,
                                            titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) {
                                client.disconnect("Disconnected. The system extension stays installed.")
                            }
                        }
                } else {
                    Button("Enable filter…") { client.activate() }
                    Button("Connect") { client.connect() }
                }
                Text(client.status).font(.caption).foregroundStyle(.secondary)
            }.disabled(client.pending)
            if let refusal = client.refusal { Text(refusal).foregroundStyle(.orange) }
            Text("Only new outbound sockets with a visible hostname are checked. Account blocks apply first. A process policy ends when that process exits. Existing connections stay open.")
            if client.connected && !client.subjectAvailable {
                Text("This process is unavailable or has changed. Choose a running process or All my apps.").foregroundStyle(.orange)
            } else if client.connected {
                SiteRuleEditor(sites: client.sites, scope: target, route: false, pending: client.pending) {
                    client.send(site: $0)
                }.id(client.siteSubject)
            } else {
                Text("Connect to the approved filter to manage site rules. Disable the filter in Process policies.")
                    .foregroundStyle(.secondary)
                OfflineProfilesButton()
            }
            Spacer(minLength: 0)
        }
        .sheet(isPresented: $choosing) {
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
                TextField("Search process name or PID", text: $query).textFieldStyle(.roundedBorder)
                if viewModel.allConnectionsError != nil { Text("The last connection snapshot is stale.").foregroundStyle(.orange) }
                List(ProcessRow.snapshot(viewModel, query: query, active: client.siteSubjects)) { row in
                    HStack {
                        Text(row.label).lineLimit(1)
                        Spacer()
                        if client.siteSubjects.contains(row.subject) { Text("Active").foregroundStyle(.secondary) }
                        Button("Choose") { client.selectSiteTarget(row.subject); choosing = false }
                            .buttonStyle(.bordered).disabled(client.pending)
                    }
                }
            }.padding(20).frame(width: 520, height: 445)
        }
        .task {
            while !Task.isCancelled {
                if client.connected { client.send() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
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
        guard scope.valid else { return }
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
            HStack {
                if !client.connected {
                    Button("Enable filter…") { client.activate() }
                    Button("Connect") { client.connect() }
                }
                Button("Disable filter…") { disabling = true }
                    .confirmationDialog("Disable the macOS filter?", isPresented: $disabling, titleVisibility: .visible) {
                        Button("Disable filter", role: .destructive) { client.configure(enable: false) }
                    } message: {
                        Text("This releases process policies and all macOS site rules. Site rules on agent routes stay active.")
                    }
                Text(client.status).font(.caption).lineLimit(2)
            }.disabled(client.pending)
            if let refusal = client.refusal { Text(refusal).font(.caption).foregroundStyle(.orange) }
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
                        }.monospacedDigit().disabled(client.pending)
                    }
                }.frame(maxHeight: 90)
            }
            HStack {
                TextField("Filter processes by name or PID", text: $query).textFieldStyle(.roundedBorder)
                Button("Refresh") { viewModel.refreshAllConnections(); viewModel.refreshPorts() }
            }
            HStack {
                Text("Destination")
                TextField("All addresses or one IP / CIDR", text: $network)
                TextField("All ports or one port", text: $port).frame(width: 160)
            }.textFieldStyle(.roundedBorder)
            Text(scope.valid ? "One rule per process. A scoped rule skips flows missing the required endpoint. Release a rule to change its scope." : "Use an IP or nonzero CIDR prefix and a port from 1 to 65535, or leave either field empty.")
                .font(.caption).foregroundStyle(scope.valid ? Color.secondary : .orange)
            if viewModel.allConnectionsError != nil { Text("Connection snapshot stale. Refresh before applying rules.").foregroundStyle(.orange) }
            List(ProcessRow.snapshot(viewModel, query: query)) { item in
                HStack {
                    Text(item.name).lineLimit(1)
                    Text("PID \(String(item.subject.pid))").foregroundStyle(.secondary)
                    Spacer()
                    Button("Pause new") { send(.pause, to: item.subject) }
                    Button("Block new", role: .destructive) { send(.block, to: item.subject) }
                }.buttonStyle(.bordered).disabled(!scope.valid || !client.connected || client.pending)
            }
        }
        .padding(22).frame(width: 740, height: 605)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if client.connected && !Task.isCancelled { client.send() }
            }
        }
        .onDisappear { client.disconnect("Closed") }
    }
}
