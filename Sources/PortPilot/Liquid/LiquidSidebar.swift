import SwiftUI

// MARK: - Liquid Sidebar

/// Workspace navigation and the filters that apply to the Ports list.
struct LiquidSidebar: View {
    /// The view model I read filter state and counts from, and mutate on taps.
    @ObservedObject var viewModel: PortViewModel
    @ObservedObject private var appSettings = AppSettings.shared
    /// Current top-level section. Bound so the sidebar
    /// can switch tabs without owning the source of truth.
    @Binding var selectedMainTab: MainTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 10)

            // Scrollable body — sections can grow beyond the pane height.
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    sectionNav
                    if selectedMainTab == .ports {
                        Divider()
                        protocolGroup
                        sourcesGroup
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }

            Divider().opacity(0.4)

            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: 188)
        .background(Theme.Surface.chromeTint)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Theme.Surface.groupedStroke)
                .frame(width: 0.5)
        }
    }

    // MARK: Brand

    private var brand: some View {
        PortPilotIdentity().padding(.bottom, 8)
    }

    // MARK: Main section nav

    private var sectionNav: some View {
        VStack(spacing: 4) {
            ForEach(MainTab.allCases, id: \.self) { tab in
                if tab == .overview { groupLabel("Monitor") }
                if tab == .firewall { groupLabel("Controls").padding(.top, 12) }
                if tab == .security { groupLabel("Tools").padding(.top, 12) }
                navItem(label: tab.rawValue, icon: tab.symbol, count: count(for: tab),
                        tint: tab == .security ? Theme.Status.warning : Theme.paletteAccent,
                        selected: selectedMainTab == tab) { selectedMainTab = tab }
            }
        }
    }

    private func count(for tab: MainTab) -> Int? {
        switch tab {
        case .network:
            return viewModel.lastSuccessfulAllConnectionsRefresh != nil && viewModel.allConnectionsError == nil
                ? viewModel.allConnections.count : nil
        case .ports: return viewModel.totalCount
        case .security: return viewModel.threatMonitor.findings.count
        case .schedules: return viewModel.cronjobs.count
        default: return nil
        }
    }

    private var protocolGroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            groupLabel("Protocol")
            filterPill("All", tint: Theme.Liquid.accentPurple, selected: viewModel.selectedProtocol == .all) {
                viewModel.selectedProtocol = .all
            }
            filterPill("TCP", tint: Theme.Action.treeView, selected: viewModel.selectedProtocol == .tcp) {
                viewModel.selectedProtocol = .tcp
            }
            filterPill("UDP", tint: Theme.Section.kubernetes, selected: viewModel.selectedProtocol == .udp) {
                viewModel.selectedProtocol = .udp
            }
        }
    }

    // MARK: Sources group

    private var sourcesGroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            groupLabel("Services")
            ForEach(PortSourceFilter.allCases) { src in
                sourceRow(src)
            }
        }
    }

    private func sourceRow(_ src: PortSourceFilter) -> some View {
        let selected = viewModel.selectedSourceFilter == src
        let count = viewModel.sourceCounts[src] ?? 0
        return Button {
            viewModel.selectedSourceFilter = src
        } label: {
            HStack(spacing: 8) {
                Image(systemName: src.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(selected ? Theme.Badge.accentText : src.color)
                    .frame(width: 14)
                Text(src.rawValue)
                    .font(appSettings.appFont(size: 11, weight: .medium))
                    .foregroundColor(selected ? Theme.Badge.accentText : .primary.opacity(0.85))
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(src.rawValue)
                Spacer(minLength: 0)
                if count > 0 {
                    Text(count.formatted(.number.notation(.compactName)))
                        .font(appSettings.appMonoFont(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel(count.formatted())
                        .foregroundColor(selected ? Theme.Badge.accentText.opacity(0.85) : .secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(selected ? Theme.Badge.accentText.opacity(0.12) : Theme.Surface.headerTint)
                        )
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.paletteAccent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Footer

    private var footer: some View {
        Button {
            (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
        } label: {
            Label("Settings", systemImage: "gearshape")
                .font(appSettings.appFont(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Helpers

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(appSettings.appFont(size: 9, weight: .semibold))
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundColor(.secondary.opacity(0.75))
            .padding(.top, 4).padding(.leading, 8)
    }

    private func navItem(label: String, icon: String, count: Int?, tint: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(selected ? Theme.Badge.accentText : tint)
                    .frame(width: 16)
                Text(label)
                    .font(appSettings.appFont(size: 13, weight: .semibold))
                    .foregroundColor(selected ? Theme.Badge.accentText : .primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help(label)
                Spacer(minLength: 0)
                if let count {
                    Text(count.formatted(.number.notation(.compactName)))
                        .monospacedDigit().font(.caption)
                        .fixedSize()
                        .accessibilityLabel(count.formatted())
                        .foregroundColor(selected ? Theme.Badge.accentText : .secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Theme.paletteAccent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func filterPill(_ label: String, tint: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                    .opacity(selected ? 0 : 1)
                Text(label)
                    .font(appSettings.appFont(size: 11, weight: .medium))
                    .foregroundColor(selected ? Theme.Badge.accentText : .primary.opacity(0.85))
                    .lineLimit(1)
                    .help(label)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.paletteAccent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
