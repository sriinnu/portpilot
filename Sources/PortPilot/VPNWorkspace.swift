import SwiftUI
import SystemConfiguration

/// Read the current network set without fetching credentials or starting a connection.
struct VPNService: Identifiable, Sendable {
    enum State: String, Sendable {
        case connected = "Connected", disconnected = "Disconnected", connecting = "Connecting"
        case disconnecting = "Disconnecting", disabled = "Disabled", unknown = "Status unavailable"
    }

    let id: String
    let name: String
    let state: State

    static func status(_ value: SCNetworkConnectionStatus) -> State {
        switch value {
        case .connected: return .connected
        case .connecting: return .connecting
        case .disconnected: return .disconnected
        case .disconnecting: return .disconnecting
        default: return .unknown
        }
    }

    static func read() -> [Self]? {
        guard let preferences = SCPreferencesCreate(nil, "PortPilot" as CFString, nil),
              let current = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(current) as? [SCNetworkService] else { return nil }

        var rows: [Self] = []
        for service in services {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let kind = SCNetworkInterfaceGetInterfaceType(interface) as String? else { continue }
            let child = SCNetworkInterfaceGetInterface(interface).flatMap { SCNetworkInterfaceGetInterfaceType($0) } as String?
            guard kind == "VPN" || kind == "IPSec" || (kind == "PPP" && child == "L2TP") else { continue }
            guard let id = SCNetworkServiceGetServiceID(service) else { return nil }
            let state: State
            if !SCNetworkServiceGetEnabled(service) {
                state = .disabled
            } else if let connection = SCNetworkConnectionCreateWithServiceID(nil, id, nil, nil) {
                state = status(SCNetworkConnectionGetStatus(connection))
            } else {
                state = .unknown
            }
            rows.append(Self(id: id as String, name: SCNetworkServiceGetName(service) as String? ?? "VPN", state: state))
        }
        return rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct VPNWorkspace: View {
    @ObservedObject var viewModel: PortViewModel
    let inspect: (UUID) -> Void
    @State private var services: [VPNService]?
    @State private var lastChecked: Date?
    @State private var readFailed = false
    @State private var refreshing = true
    @State private var refresh = 0
    @State private var creating = false
    @State private var settingsFailed = false

    private var routes: [ProxySession] { viewModel.proxySessions.filter { $0.agentRoute != nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("VPN & tunnels").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        refreshing = true
                        refresh += 1
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(refreshing)
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Mac VPN", systemImage: "lock.shield").font(.headline)
                        Spacer()
                        Button("Open VPN Settings…") {
                            let url = URL(string: "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension")!
                            settingsFailed = !NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    vpnList
                    if settingsFailed { NetworkNotice(message: "Open System Settings and search for VPN.") }
                    Text("Connect or disconnect in System Settings or your VPN app. Your provider controls which traffic uses the tunnel. PortPilot reads local status without checking your public IP.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(18).background(Theme.Surface.chromeTint, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Terminal routes", systemImage: "terminal").font(.headline)
                        Spacer()
                        Button { creating = true } label: { Label("New route", systemImage: "plus") }
                    }
                    Text("For a separate route per Terminal, use the local proxy port from a trusted VPN client. Only programs that honor proxy settings will follow the route.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if routes.isEmpty {
                        HStack(spacing: 10) {
                            Label("Terminal", systemImage: "terminal")
                            Image(systemName: "arrow.right")
                            Text("PortPilot")
                            Image(systemName: "arrow.right")
                            Text("Local SOCKS5 or HTTP CONNECT proxy")
                        }
                        .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(Theme.paletteAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    }
                    ForEach(routes) { session in
                        if let route = session.agentRoute {
                            Divider()
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(route.name).fontWeight(.medium)
                                    Text("\(route.gateway.rawValue) · 127.0.0.1:\(String(route.port)) → :\(String(route.gatewayPort))")
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Inspect route") { inspect(session.id) }
                                    .accessibilityLabel("Inspect \(route.name)")
                            }
                        }
                    }
                    Text("A VPN profile alone doesn’t supply a local proxy port. A listening route doesn’t prove the VPN is connected.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(18).background(Theme.Surface.chromeTint, in: RoundedRectangle(cornerRadius: 14))
            }
            .frame(maxWidth: 920, alignment: .leading).padding(22).frame(maxWidth: .infinity)
        }
        .task(id: refresh) {
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .utility) { VPNService.read() }.value
                guard !Task.isCancelled else { return }
                if let snapshot {
                    services = snapshot
                    lastChecked = .now
                }
                readFailed = snapshot == nil
                refreshing = false
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .themedSheet(isPresented: $creating) {
            NewAgentRoute { session in
                viewModel.proxySessions.append(session)
                creating = false
                inspect(session.id)
            }
        }
    }

    @ViewBuilder private var vpnList: some View {
        if readFailed {
            NetworkNotice(message: services == nil
                ? "Couldn’t read VPN status. Check System Settings or your VPN app."
                : "Couldn’t refresh VPN status. Showing the last results.")
        }
        if let services {
            ForEach(services) { service in
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text(service.name).fontWeight(.medium).lineLimit(2)
                    Spacer(minLength: 8)
                    Label(service.state.rawValue, systemImage: service.state == .connected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(service.state == .connected ? Theme.paletteAccent : Color.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }.accessibilityElement(children: .combine)
            }
            if services.isEmpty {
                Text("No VPN profiles visible to PortPilot. Check your provider’s app or add a VPN in System Settings.")
            }
        }
        if refreshing {
            ProgressView("Checking VPN profiles…")
                .controlSize(.small)
        } else if let lastChecked {
            Text("Last checked \(lastChecked.formatted(date: .omitted, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
