import SwiftUI
import AppKit

// MARK: - Main Tab
enum MainTab: String, CaseIterable {
    case overview = "Overview"
    case ports = "Ports"
    case network = "Connections"
    case firewall = "Firewall"
    case rules = "Rules"
    case vpn = "VPN"
    case security = "Security"
    case schedules = "Schedules"

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .ports: return Theme.Icon.portsTab
        case .network: return "point.3.connected.trianglepath.dotted"
        case .firewall: return "shield.lefthalf.filled"
        case .rules: return "list.bullet.rectangle"
        case .vpn: return "lock.shield"
        case .security: return "waveform.path.ecg"
        case .schedules: return "clock"
        }
    }

    static let networkTools: [MainTab] = [.network, .firewall, .rules, .vpn]
}

/// Owned by the window delegate so notification routes survive window creation
/// and can also select a destination in an already-open window.
final class MainWindowNavigation: ObservableObject {
    @Published var selectedTab: MainTab = .overview
}

// MARK: - Content View
struct ContentView: View {
    @EnvironmentObject var viewModel: PortViewModel
    @ObservedObject private var appSettings = AppSettings.shared
    @StateObject private var metrics = LiveMetricsHistory()
    @StateObject private var palette = CommandPaletteController()
    @State private var showConfirmation = false
    @State private var portToKill: PortProcess?
    /// Snapshot of the last error, taken the moment it's raised. The model
    /// auto-consumes errorMessage after 4s (the dropdown banner fades); the
    /// alert outlives that because it owns this copy, not the shared string.
    @State private var alertErrorMessage: String?
    @ObservedObject var navigation = MainWindowNavigation()
    @State private var selectedCronjob: CronjobEntry?
    @State private var inspectorTab: InspectorTab = .overview

    private var selectedMainTab: MainTab {
        get { navigation.selectedTab }
        nonmutating set { navigation.selectedTab = newValue }
    }

    private var paletteActions: [CommandItem] {
        [
            CommandItem(
                icon: Theme.Icon.refresh,
                title: "Refresh Ports",
                subtitle: "Rescan open TCP/UDP sockets",
                tint: Theme.Action.refresh,
                action: { viewModel.refreshPorts() }
            ),
            CommandItem(
                icon: "stop.circle.fill",
                title: "Kill All Visible",
                subtitle: "Terminate every process in the current list",
                tint: Theme.Action.kill,
                action: { viewModel.killSelectedPorts(Set(viewModel.filteredPorts)) }
            ),
            CommandItem(
                icon: "clock.fill",
                title: "Go to Schedules",
                subtitle: "Switch to the cronjob tab",
                tint: Theme.Status.warning,
                action: { selectedMainTab = .schedules }
            ),
            CommandItem(
                icon: Theme.Icon.portsTab,
                title: "Go to Ports",
                subtitle: "Switch back to the port list",
                tint: Theme.Liquid.accentPurple,
                action: { selectedMainTab = .ports }
            ),
            CommandItem(icon: MainTab.overview.symbol, title: "Open Overview",
                        subtitle: "Traffic, connections and offline link checks", tint: Theme.paletteAccent,
                        action: { selectedMainTab = .overview }),
            CommandItem(icon: MainTab.network.symbol, title: "Open Connections",
                        subtitle: "Connections, proxy routes and activity", tint: Theme.paletteAccent,
                        action: { selectedMainTab = .network }),
            CommandItem(icon: MainTab.firewall.symbol, title: "Open Firewall",
                        subtitle: "Site rules, process policies and macOS filter setup", tint: Theme.paletteAccent,
                        action: { selectedMainTab = .firewall }),
            CommandItem(icon: MainTab.vpn.symbol, title: "VPN and tunnels",
                        subtitle: "Check VPN status or route a Terminal through a local proxy", tint: Theme.paletteAccent,
                        action: { selectedMainTab = .vpn }),
            CommandItem(
                icon: "shield.lefthalf.filled",
                title: "Go to Security",
                subtitle: "Review threat findings",
                tint: Theme.Status.error,
                action: { selectedMainTab = .security }
            ),
            CommandItem(
                icon: "waveform.path.ecg",
                title: "Open Metrics Tab",
                subtitle: "Show live CPU / memory for the selected port",
                tint: Theme.Status.warning,
                action: { inspectorTab = .metrics }
            ),
            CommandItem(
                icon: "text.alignleft",
                title: "Open Logs Tab",
                subtitle: "Tail the inspector log stream",
                tint: Theme.Action.treeView,
                action: { inspectorTab = .logs }
            ),
            CommandItem(
                icon: Theme.Icon.settings,
                title: "Open Settings",
                subtitle: "Theme, fonts, behavior",
                tint: Theme.Classification.system,
                action: {
                    if let delegate = NSApp.delegate as? AppDelegate {
                        delegate.openSettingsWindow()
                    }
                }
            )
        ]
    }

    var body: some View {
        DesignWorkspace(
            viewModel: viewModel, selectedTab: $navigation.selectedTab,
            onKill: { port in
                if appSettings.confirmBeforeKill { portToKill = port; showConfirmation = true }
                else { viewModel.killPort(port) }
            },
            onPauseResume: { port in
                if port.isStopped { viewModel.resumeProcess(port) } else { viewModel.pauseProcess(port) }
            },
            onCommands: { palette.toggle() },
            inspector: {
                VStack(spacing: 0) {
                    InspectorTabBar(selection: $inspectorTab)
                    switch inspectorTab {
                    case .overview: ConfigurationPanel(port: viewModel.selectedPort, viewModel: viewModel)
                    case .metrics: InspectorMetricsPane(port: viewModel.selectedPort, metrics: metrics, viewModel: viewModel)
                    case .logs: LogsPanel(viewModel: viewModel, selectedPort: viewModel.selectedPort)
                    case .timeline: TimelinePanel(viewModel: viewModel, selectedPort: viewModel.selectedPort)
                    }
                }
            },
            schedules: {
                HSplitView {
                    CronjobListPanel(viewModel: viewModel, selectedCronjob: $selectedCronjob).frame(minWidth: 280, maxWidth: 440)
                    VStack(spacing: 0) {
                        CronjobConfigurationPanel(cronjob: selectedCronjob, viewModel: viewModel)
                        Divider()
                        CronjobLogsPanel(viewModel: viewModel)
                    }.frame(minWidth: 350)
                }
            }
        )
        .onAppear { metrics.start(viewModel: viewModel) }
        .onDisappear { metrics.stop() }
        // Command palette overlay — ⌘K toggles.
        .overlay {
            if palette.isPresented {
                CommandPaletteView(
                    controller: palette,
                    viewModel: viewModel,
                    actions: paletteActions,
                    onSelectPort: { port in
                        viewModel.selectedPort = port
                        selectedMainTab = .ports
                    }
                )
                .transition(.opacity)
            }
        }
        .background(
            Button(action: { palette.toggle() }) { Color.clear }
                .keyboardShortcut("k", modifiers: .command)
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
        .animation(.easeInOut(duration: 0.18), value: palette.isPresented)
        .alert("Kill Process", isPresented: $showConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Kill", role: .destructive) {
                if let port = portToKill {
                    viewModel.killPort(port)
                }
            }
        } message: {
            if let target = portToKill {
                Text("Terminate \(target.command) (pid \(target.pid)) on port \(target.port)?")
            }
        }
        .alert("Error", isPresented: .init(
            get: { alertErrorMessage != nil },
            set: { if !$0 { alertErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            if let error = alertErrorMessage {
                Text(error)
            }
        }
        .onChange(of: viewModel.errorMessage) { msg in
            if let msg { alertErrorMessage = msg }
        }
        .overlay(alignment: .top) {
            if let success = viewModel.successMessage {
                SuccessToast(message: success)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !viewModel.proxySessions.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: Theme.Icon.proxyActive)
                        .font(.system(size: 11))
                        .foregroundColor(Theme.Section.ssh)
                    Text("\(viewModel.proxySessions.count) active proxy")
                        .font(.system(size: 11, weight: .medium))
                    Button(action: { viewModel.stopAllProxies() }) {
                        Text("Stop All")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Theme.Action.kill)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Theme.Surface.controlBackground)
                        .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                )
                .padding(12)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: viewModel.successMessage)
        .onAppear {
            // Sync force kill setting
            viewModel.forceKill = appSettings.defaultForceKill
        }
    }
}

// MARK: - Success Toast
struct SuccessToast: View {
    let message: String
    @ObservedObject private var appSettings = AppSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Theme.Icon.checkmark)
                .font(appSettings.appFont(size: 16, weight: .semibold))
                .foregroundStyle(Theme.Status.connected)
            Text(message)
                .font(appSettings.appFont(size: 13, weight: .medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Theme.Surface.controlBackground)
                .shadow(color: .black.opacity(0.1), radius: 8, x: 0, y: 4)
        )
        .padding(.top, 12)
    }
}

// MARK: - Preview
#Preview {
    ContentView()
        .environmentObject(PortViewModel())
        .frame(width: 1000, height: 650)
}
