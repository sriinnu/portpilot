import SwiftUI

struct WebsiteReportView: View {
    typealias Region = EndpointCountries.Region
    let report: WebsiteReport
    let sample: Bool
    @State private var step = 0
    @State private var selected: Region?
    private var hop: WebsiteReport.Hop { report.hops[step] }
    private var route: [Region?] {
        report.hops.map { $0.peers.first(where: \.observed)?.country.map(Region.country) }
    }
    private var pins: [CountryMap.Pin] {
        var addresses = [Region: Set<String>]()
        for peer in report.hops.flatMap(\.peers) {
            if let code = peer.country { addresses[.country(code), default: []].insert(peer.ip) }
        }
        return addresses.map { CountryMap.Pin(id: $0.key, count: $0.value.count) }
            .sorted { $0.id.name < $1.id.name }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(verbatim: report.submitted).font(.title3.bold()).lineLimit(1)
                    Spacer()
                    if sample { Label("Offline sample · Fictional data", systemImage: "testtube.2").bold() }
                    else { Text("Cloudflare URL Scanner") }
                    if let time = report.observedAt { Text(time, style: .date).foregroundStyle(.secondary) }
                }
                if report.flagged == true {
                    Label("Cloudflare flagged this page as malicious. Avoid opening it.", systemImage: "exclamationmark.octagon.fill")
                        .font(.headline).foregroundStyle(Theme.Status.error)
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(alignment: .top, spacing: 12) {
                    CountryMap(pins: pins, route: route, selected: selected ?? route[step]) { region in
                        let matches = report.hops.indices.filter { n in
                            report.hops[n].peers.contains { $0.country == region.code }
                        }
                        if let first = matches.first {
                            step = matches.first(where: { $0 > step }) ?? first
                            selected = region
                        }
                    }
                    .frame(height: 196)
                    .background(Theme.Surface.groupedFill, in: RoundedRectangle(cornerRadius: 12))
                    navigation
                }
                Text(pins.isEmpty ? "No mappable country was reported. See the addresses below." :
                    "Select a country to cycle through its stops. Lines connect observed countries. Pins include DNS answers. Locations are approximate and may show a CDN.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if report.incomplete {
                    Label("Partial route. Some navigation details are unavailable.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.Status.warning)
                }
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Stop \(step + 1) · Port \(hop.port)", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.headline)
                        Text(verbatim: hop.address).font(.callout.monospaced()).textSelection(.enabled)
                        if hop.peers.isEmpty { Text("No IP addresses reported.").foregroundStyle(.secondary) }
                        ForEach(hop.peers) { peer in
                            peerRow(peer)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    certificate.frame(width: 295, alignment: .leading)
                }.padding(14).background(Theme.Surface.groupedFill, in: RoundedRectangle(cornerRadius: 12))
                signals
            }.padding(.trailing, 6)
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Redirects & navigation · \(report.hops.count)").font(.headline).accessibilityAddTraits(.isHeader)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(report.hops.indices, id: \.self) { i in
                            let item = report.hops[i]
                            Button {
                                step = i
                                selected = nil
                            } label: {
                                HStack {
                                    Text("\(i + 1)").font(.caption.bold()).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: item.host).lineLimit(1).truncationMode(.middle).bold()
                                        Text(verbatim: item.peers.first(where: \.observed)?.ip ?? "IP unavailable")
                                            .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 0)
                                    Text(item.status.map { String($0) } ?? "—").monospacedDigit()
                                }.padding(8).contentShape(Rectangle())
                                    .background(Theme.paletteAccent.opacity(step == i ? 0.19 : 0.04),
                                                in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(step == i ? .isSelected : [])
                                .accessibilityHint("Show this stop’s address and certificate")
                                .id(i)
                        }
                    }
                }.onChange(of: step) { reader.scrollTo($0, anchor: .center) }
            }
        }.frame(width: 266, height: 196, alignment: .topLeading)
    }

    private func peerRow(_ peer: WebsiteReport.Peer) -> some View {
        let location = [peer.city, peer.region, peer.country.map { Region.country($0).name }]
            .compactMap { $0 }.joined(separator: ", ")
        let network = [peer.asn, peer.network].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(peer.observed ? "Connected · \(peer.family)" : "DNS answer · \(peer.family)").font(.caption.bold())
                Text(verbatim: peer.ip).font(.body.monospaced()).textSelection(.enabled)
            }
            Text(verbatim: location.isEmpty ? "Location unavailable" : location)
            Text(verbatim: network.isEmpty ? "Network unavailable" : network).foregroundStyle(.secondary)
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.paletteAccent.opacity(selected?.code != nil && selected?.code == peer.country ? 0.14 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
    }

    private var certificate: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("SSL / TLS", systemImage: "doc.text.magnifyingglass").font(.headline)
            if let tls = hop.tls {
                Text(verbatim: [tls.version, tls.state, tls.cipher].compactMap { $0 }.joined(separator: " · "))
                Text(verbatim: "Subject  " + (tls.subject ?? "Unavailable"))
                Text(verbatim: "Issuer  " + (tls.issuer ?? "Unavailable"))
                if let start = tls.start { Text("Valid from  \(start, style: .date)") }
                if let end = tls.end {
                    Text("Expires  \(end, style: .date)")
                    if end < (report.observedAt ?? Date()) {
                        Text("Expired at scan time").foregroundStyle(Theme.Status.warning)
                    }
                } else { Text("Expiry unavailable") }
            } else {
                Text(hop.address.hasPrefix("http://") ? "Unencrypted HTTP" : "Certificate details unavailable")
                    .foregroundStyle(.secondary)
            }
        }.font(.callout).textSelection(.enabled)
    }

    private var signals: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What to check").font(.headline).accessibilityAddTraits(.isHeader)
            if let registered = report.registered, let domain = report.apex {
                let days = max(0, Int((report.observedAt ?? Date()).timeIntervalSince(registered) / 86400))
                Text("\(domain) registered \(registered, style: .date) · \(days) days old at scan time")
                if days < 30 { Text("Recently registered domain").foregroundStyle(Theme.Status.warning) }
            } else { Text("Registration date unavailable").foregroundStyle(.secondary) }
            ForEach(report.findings, id: \.self) { finding in
                Label { Text(verbatim: finding) } icon: { Image(systemName: "exclamationmark.triangle") }
            }
            if report.flagged == nil { Text("No provider verdict available.").foregroundStyle(.secondary) }
            Text("A valid certificate or an unflagged scan can’t establish that a website is trustworthy.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

extension WebsiteReport {
    static var example: Self {
        let date = Date(timeIntervalSince1970: 1_798_675_200)
        func stop(_ host: String, _ status: Int, _ ip: String, _ city: String, _ code: String, _ asn: String) -> Hop {
            var peers = [Peer(ip: ip, country: code, region: nil, city: city, asn: asn, network: "Example Edge", observed: true)]
            if status == 200 {
                peers.append(Peer(ip: "2001:db8::14", country: "IN", region: "Telangana", city: "Hyderabad",
                                  asn: "AS64502", network: "Example Edge", observed: false))
            }
            let tls = TLS(issuer: "Example CA", subject: host, version: "TLS 1.3", cipher: "AES_128_GCM",
                          state: "secure", start: date.addingTimeInterval(-864000), end: date.addingTimeInterval(6912000))
            return Hop(address: "https://\(host)/", host: host, port: 443, status: status, peers: peers, tls: tls)
        }
        return Self(hops: [stop("go.example.org", 302, "192.0.2.7", "Seattle", "US", "AS64500"),
                           stop("edge.example.net", 301, "198.51.100.8", "Frankfurt", "DE", "AS64501"),
                           stop("example.com", 200, "203.0.113.14", "Hyderabad", "IN", "AS64502")],
                    submitted: "go.example.org", apex: "example.org", observedAt: date,
                    findings: ["The page changed host during navigation."], flagged: nil, incomplete: false,
                    registered: date.addingTimeInterval(-86400 * 730))
    }
}
