import SwiftUI

struct CountrySnapshot: Identifiable {
    let id = UUID()
    let groups: [EndpointCountries.Group]
    let initial: EndpointCountries.Region?
    let date: Date?
    let stale: Bool

    func rows(in region: EndpointCountries.Region?, search: String) -> [EstablishedConnection] {
        let rows = region.map { id in groups.first { $0.id == id }?.rows ?? [] } ?? groups.flatMap(\.rows)
        return ConnectionSearch(query: search).results(in: rows)
    }

    var emptyMessage: String {
        if date == nil { return stale ? "TCP discovery failed before a snapshot was available." : "Waiting for the first TCP snapshot…" }
        if groups.isEmpty {
            return stale ? "The last successful snapshot had no established TCP connections." : "No established TCP connections in this snapshot."
        }
        return "No matching endpoints."
    }
}

struct CountryExplorer: View {
    @Environment(\.dismiss) private var dismiss
    let snapshot: CountrySnapshot
    let macLocation: MacMapLocation
    let inspect: (EstablishedConnection) -> Void
    @State private var region: EndpointCountries.Region?
    @State private var search = ""

    init(snapshot: CountrySnapshot, macLocation: MacMapLocation, inspect: @escaping (EstablishedConnection) -> Void) {
        self.snapshot = snapshot
        self.macLocation = macLocation
        self.inspect = inspect
        _region = State(initialValue: snapshot.initial)
    }

    private var matches: [EstablishedConnection] {
        snapshot.rows(in: region, search: search)
    }

    private func select(_ group: EndpointCountries.Group?) {
        search = ""
        region = group?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Remote endpoints", systemImage: "globe").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let date = snapshot.date {
                    Text(snapshot.stale ? "Last successful snapshot" : "Snapshot").foregroundStyle(.secondary)
                    Text(date, style: .time).monospacedDigit()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Estimated countries for established TCP peers. Known local listening ports are listed separately. Direction and server location can be uncertain, especially with proxies and VPNs.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                MacCountryMap(groups: snapshot.groups, selected: region, location: macLocation) { select($0) }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        Button("All groups") { select(nil) }
                            .accessibilityAddTraits(region == nil ? .isSelected : [])
                        ForEach(snapshot.groups) { item in
                            Button { select(item) } label: {
                                HStack {
                                    Text(item.id.name).lineLimit(2)
                                    Spacer()
                                    Text("\(item.rows.count)").monospacedDigit()
                                }.padding(7).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background(item.id == region ? Theme.paletteAccent.opacity(0.17) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .accessibilityAddTraits(item.id == region ? .isSelected : [])
                        }
                    }
                }.frame(width: 175)
            }.frame(height: 228)
            Divider()
            HStack {
                Text(region?.name ?? "All endpoints").font(.headline).accessibilityAddTraits(.isHeader)
                Text("\(matches.count)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                TextField("Filter app, PID, IP or port", text: $search).frame(width: 230)
            }
            if matches.isEmpty {
                Text(snapshot.emptyMessage)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .center, spacing: 14) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.processName).lineLimit(1).truncationMode(.middle).help(row.processName)
                                    Text("PID \(String(row.pid))").font(.caption).foregroundStyle(.secondary)
                                }.frame(width: 138, alignment: .leading)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Remote  \(row.remoteAddress)").font(.system(.body, design: .monospaced))
                                    if let hostname = row.remoteHostname, !hostname.isEmpty {
                                        Text("Hostname  \(hostname)").font(.system(.caption, design: .monospaced))
                                    }
                                    Text("Local   \(row.localAddress)").font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("Connections") {
                                    dismiss()
                                    inspect(row)
                                }.help("Find this remote endpoint in the latest connection list")
                            }.padding(.vertical, 7)
                            Divider()
                        }
                    }.id(region)
                }
            }
        }
        .padding(22).frame(width: 800, height: 592)
        .background(Theme.Surface.windowBackground)
    }
}

struct CountrySummary: View {
    @ObservedObject var store: CountryStore
    let rows: [EstablishedConnection]
    let ports: [PortProcess]
    private var groups: [EndpointCountries.Group] {
        EndpointCountries.groups(rows, ports: ports, using: store.index)
    }
    let select: (EndpointCountries.Region?) -> Void
    let status: String?

    var body: some View {
        let groups = self.groups
        MacCountryMap(groups: groups, selected: nil, location: store.macLocation) { select($0.id) }
            .overlay(alignment: .bottomLeading) {
                if let hint = hint(groups) {
                    Text(hint).font(.caption).padding(5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
            }
        HStack(spacing: 8) {
            Menu {
                Button("All groups") { select(nil) }
                Divider()
                ForEach(groups) { group in
                    Button("\(group.id.name) · \(group.rows.count)") { select(group.id) }
                }
            } label: {
                let count = groups.compactMap(\.id.code).count
                Label(count == 0 ? "Endpoints" : count == 1 ? "1 country" : "\(count) countries", systemImage: "globe")
            }.fixedSize().disabled(groups.isEmpty)
            Spacer(minLength: 0)
            if store.index != nil {
                Text("[DB-IP](https://db-ip.com)").font(.caption).help("Country data attribution · opens db-ip.com")
            } else if !store.loading {
                Text("[Get CSV](https://db-ip.com/db/download/ip-to-country-lite)").font(.caption)
                    .help("Open DB-IP in your browser. Unzip the Country Lite CSV before importing.")
            }
            Button { store.choose() } label: {
                if store.index == nil { Text("Import countries…") }
                else { Image(systemName: "square.and.arrow.down") }
            }
            .disabled(store.loading)
            .help("Import DB-IP Country Lite CSV for offline IP lookups")
            .accessibilityLabel("Import country data")
        }.controlSize(.small)
        .task { await store.start() }
        .alert("Country data", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private func hint(_ groups: [EndpointCountries.Group]) -> String? {
        if store.loading { return "Loading country data…" }
        if let status { return status }
        if store.index == nil { return "Import DB-IP Country Lite CSV to map IPs offline." }
        if groups.isEmpty { return "No established TCP peers." }
        if groups.allSatisfy({ $0.id.code == nil }) { return "No mapped public peers. Browse all groups below." }
        return nil
    }
}
