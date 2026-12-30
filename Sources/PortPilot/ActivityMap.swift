import SwiftUI

extension Color {
    static let activityPort = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemTeal : NSColor(srgbRed: 0.02, green: 0.40, blue: 0.44, alpha: 1)
    })
    static let activityPeer = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.68, green: 0.66, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.30, green: 0.28, blue: 0.75, alpha: 1)
    })
}

struct ActivityMap: View {
    let links: [ActivityLink]
    @State private var selected: ActivityLink.Process?
    @State private var search = ""
    @State private var page = 0
    private let pageSize = 5

    var body: some View {
        let filtered = links.filter {
            search.isEmpty || $0.process.name.localizedCaseInsensitiveContains(search)
                || String($0.process.pid).contains(search) || $0.endpoint.localizedCaseInsensitiveContains(search)
        }
        let grouped = Dictionary(grouping: filtered, by: \.process)
        let processes = grouped.keys.sorted {
            let countA = grouped[$0]?.count ?? 0, countB = grouped[$1]?.count ?? 0
            return countA == countB ? ($0.name, $0.pid) < ($1.name, $1.pid) : countA > countB
        }
        let current = selected.flatMap { grouped[$0] == nil ? nil : $0 } ?? processes.first
        let peers = filtered.lazy.filter(\.kind.isPeer).count
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Label("\(processes.count) processes", systemImage: "square.stack.3d.up")
                Label("\(filtered.count - peers) ports", systemImage: "circle.hexagongrid").foregroundStyle(Color.activityPort)
                Label("\(peers) peers", systemImage: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.activityPeer)
                Spacer()
                TextField("Process, PID or endpoint", text: Binding(get: { search }, set: { search = $0; page = 0 }))
                    .textFieldStyle(.roundedBorder).frame(width: 198)
            }.font(.callout.weight(.medium))
            if let current, let connections = grouped[current] {
                HStack(spacing: 15) {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(processes, id: \.self) { process in
                                Button { selected = process; page = 0 } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(process.name).lineLimit(1).fontWeight(.medium)
                                            Text("PID " + String(process.pid)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(grouped[process]?.count ?? 0)").foregroundStyle(.secondary).font(.caption.monospacedDigit())
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(current == process ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(width: 176)
                    Divider()
                    diagram(current, links: connections.sorted {
                        ($0.kind.isPeer ? 1 : 0, $0.kind.rawValue, $0.endpoint) < ($1.kind.isPeer ? 1 : 0, $1.kind.rawValue, $1.endpoint)
                    })
                }
                Text("Grouped by observed name and PID. A peer can be either side of a connection.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(links.isEmpty ? "No sockets observed in this sample." : "No matches in this sample.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func diagram(_ process: ActivityLink.Process, links: [ActivityLink]) -> some View {
        let last = (links.count - 1) / pageSize
        let index = min(page, last)
        let rows = Array(links.dropFirst(index * pageSize).prefix(pageSize))
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                VStack(spacing: 6) {
                    Image(systemName: "cpu").font(.title2).foregroundStyle(.tint)
                    Text(process.name).fontWeight(.semibold).lineLimit(2)
                    Text("PID " + String(process.pid)).monospacedDigit().foregroundStyle(.secondary)
                }.frame(width: 125).padding(.vertical, 16)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor.opacity(0.3)))
                Canvas { context, size in
                    for (n, link) in rows.enumerated() {
                        let y = size.height * (CGFloat(n) + 0.5) / CGFloat(rows.count)
                        let middle = size.width / 2
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: size.height / 2))
                        path.addCurve(to: CGPoint(x: size.width, y: y),
                                      control1: CGPoint(x: middle, y: size.height / 2), control2: CGPoint(x: middle, y: y))
                        context.stroke(path, with: .color(link.kind.isPeer ? .indigo : .teal), lineWidth: 1.5)
                    }
                }.frame(minWidth: 34, maxWidth: .infinity)
                VStack(spacing: 0) {
                    ForEach(rows, id: \.self) { link in
                        HStack(spacing: 10) {
                            let tint: Color = link.kind.isPeer ? .activityPeer : .activityPort
                            Circle().fill(tint).frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.kind.transport + (link.kind.isPeer ? " peer" : " port"))
                                    .font(.caption.weight(.medium)).foregroundStyle(tint)
                                Text(link.endpoint).font(.system(.callout, design: .monospaced))
                                    .lineLimit(1).truncationMode(.middle).help(link.endpoint).textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 10).frame(height: 44)
                            .background(Theme.Surface.controlBackground, in: RoundedRectangle(cornerRadius: 9))
                            .frame(height: 52)
                    }
                }.frame(width: 272)
            }.frame(height: CGFloat(rows.count) * 52).frame(maxHeight: .infinity)
            if last > 0 {
                HStack {
                    Button { page = index - 1 } label: { Image(systemName: "chevron.left") }.disabled(index == 0)
                    Text("\(index + 1) of \(last + 1)").font(.caption.monospacedDigit())
                    Button { page = index + 1 } label: { Image(systemName: "chevron.right") }.disabled(index == last)
                }.controlSize(.small)
            }
        }
    }
}
