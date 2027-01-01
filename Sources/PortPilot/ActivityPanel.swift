import SwiftUI

@MainActor
func copyActivityText(_ text: String) throws {
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(text, forType: .string) else { throw CocoaError(.fileWriteUnknown) }
}

struct ActivityButton: View {
    @ObservedObject var store: ActivityRunStore
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            if store.live != nil {
                Label("Recording", systemImage: "record.circle.fill").foregroundStyle(.red)
            } else {
                Label("Activity", systemImage: "waveform.path.ecg")
            }
        }
        .help(store.live == nil ? "Record and compare network activity" : "Recording network activity. Open to review or stop.")
        .themedSheet(isPresented: $showing) { ActivityPanel(store: store) }
    }
}

extension ActivityRun {
    var title: String { name.isEmpty ? "Run at \(started.formatted(date: .omitted, time: .standard))" : name }
    var subtitle: String { started.formatted(date: .abbreviated, time: .shortened) }
}

struct ActivityPanel: View {
    @ObservedObject var store: ActivityRunStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var name = ""
    @State private var removing: ActivityRun?
    private var current: ActivityRun? { store.runs.first(where: { $0.id == selected }) ?? store.runs.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Network activity", systemImage: "waveform.path.ecg").font(.title2.bold())
                Spacer()
                if let live = store.live {
                    Button { selected = live.id } label: {
                        Label(live.title, systemImage: "record.circle.fill").foregroundStyle(.red).lineLimit(1)
                    }.buttonStyle(.plain)
                    Button("Stop recording") { store.stop() }
                } else {
                    TextField("Run name (optional)", text: $name)
                        .textFieldStyle(.roundedBorder).frame(width: 188)
                    Button {
                        if let id = store.start(name) { selected = id; name = "" }
                    } label: { Label("Record", systemImage: "record.circle") }
                    .buttonStyle(.borderedProminent)
                    .help("Sample visible TCP and UDP sockets on this Mac until stopped or the recording fills.")
                }
                Divider().frame(height: 18)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                if let run = current {
                    ActivityDetail(run: run, store: store, onRemove: { removing = run }).id(run.id)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 42)).foregroundStyle(.tint)
                        Text(store.busy ? "Loading saved runs…" : "What changed between runs?").font(.title2.bold())
                        Text("Record before you start a task. Rewind to see each process’s ports and peers, then compare with another run.")
                            .frame(maxWidth: 355).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Label(store.live == nil ? "Recording checks visible sockets about every 15 seconds." : "Recording continues after closing this panel.",
                      systemImage: store.live == nil ? "clock" : "record.circle")
                Spacer()
                Text("Saving keeps process labels, PIDs, ports and peer addresses on this Mac.")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 15).padding(.vertical, 9)
        }
        .frame(width: 960, height: 610)
        .task {
            await store.load()
            if selected == nil { selected = store.runs.first?.id }
        }
        .alert("Activity", isPresented: Binding(get: { store.issue != nil }, set: { if !$0 { store.issue = nil } })) {
            Button("OK") { store.issue = nil }
        } message: { Text(store.issue ?? "") }
        .confirmationDialog("Delete this activity run?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { run in
            Button("Delete run", role: .destructive) { Task { await store.remove(run) } }
        } message: { run in Text("\(run.title) · \(run.subtitle). Its recorded samples will be lost.") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Runs").font(.headline)
                Spacer()
                Text("\(store.saved.count) / \(ActivityArchive.maxRuns) saved").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 6)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(store.runs) { run in
                        Button { selected = run.id } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(run.title).fontWeight(.semibold).lineLimit(1)
                                Text(run.subtitle).foregroundStyle(.secondary).font(.caption)
                                HStack(spacing: 4) {
                                    if run.isLive {
                                        Label("Recording", systemImage: "record.circle.fill").foregroundStyle(.red)
                                    } else if store.saved.contains(run.id) {
                                        Label("Saved", systemImage: "checkmark.circle")
                                    } else {
                                        Label("Temporary", systemImage: "clock")
                                    }
                                    if run.coverageGaps > 0 { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                                }.font(.caption).foregroundStyle(.secondary)
                                if let context = run.context {
                                    Label(context.appName, systemImage: "link").font(.caption).foregroundStyle(Color.accentColor)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(current?.id == run.id ? Color.accentColor.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .contextMenu {
                            if store.saved.contains(run.id) {
                                let command = "portpilot activity --run \(run.id.uuidString)"
                                Button("Copy CLI command for summary") { copyCommand(command) }
                                if run.context != nil {
                                    Button("Copy CLI command for linked report") {
                                        copyCommand(command + " --linked")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Text("Temporary runs disappear when PortPilot quits.").font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(6)
        }.padding(10).frame(width: 192).background(Theme.Surface.chromeTint)
    }

    private func copyCommand(_ command: String) {
        do { try copyActivityText(command) }
        catch { store.issue = "Couldn't copy the command." }
    }
}

private struct ActivityDetail: View {
    enum Tab: String, CaseIterable { case map = "Map", changes = "Changes", compare = "Compare", session = "Session" }
    let run: ActivityRun
    @ObservedObject var store: ActivityRunStore
    let onRemove: () -> Void
    @State private var tab = Tab.map
    @State private var cursor: Int?
    @State private var reference: UUID?
    @State private var copied = false
    private var choices: [ActivityRun] { store.runs.filter { $0.id != run.id && !$0.isLive && $0.successful > 0 } }
    private var other: ActivityRun? { choices.first { $0.id == reference } ?? choices.first }
    private var position: Int { cursor ?? max(0, run.samples.count - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.title).font(.title3.bold()).lineLimit(1)
                    Text("\(run.subtitle) · \(run.successful) samples recorded · \(run.coverageGaps) gaps")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !run.isLive {
                    if !store.saved.contains(run.id) {
                        Button("Save on Mac") { Task { await store.save(run) } }.disabled(store.busy || run.successful == 0)
                    }
                    Button(copied ? "Copied" : "Copy summary") { copy() }
                        .help("Copies run IDs, times and counts. Excludes session IDs, labels and addresses.")
                        .disabled(run.successful == 0 || (tab == .compare && other == nil))
                    Button(role: .destructive, action: onRemove) { Image(systemName: "trash") }
                        .disabled(store.busy).help("Delete run")
                }
            }
            HStack {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 332)
                Spacer()
                if run.end == .capacity {
                    Label("Stopped at recording limit", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if run.coverageGaps > 0 {
                    Label("Observations have gaps", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text("Short connections can fall between samples.").foregroundStyle(.secondary).font(.caption)
                }
            }
            Divider()
            switch tab {
            case .session:
                ActivityContextView(run: run, store: store) { id in
                    reference = id
                    tab = .compare
                }.id(run.context != nil)
            case _ where run.samples.isEmpty:
                message(run.isLive ? "Waiting for the first sample…" : "Stopped before a sample arrived.")
            case .map:
                scrubber
                if let links = run.map(at: position) {
                    ActivityMap(links: links)
                } else {
                    message("This sample was unavailable. Select another point in time.")
                }
            case .changes: changes
            case .compare: comparison
            }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func message(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scrubber: some View {
        HStack(spacing: 10) {
            Text(run.samples[position].date.formatted(date: .omitted, time: .standard)).monospacedDigit()
            Button { cursor = position - 1 } label: { Image(systemName: "chevron.left") }.disabled(position == 0)
            Slider(value: Binding(get: { Double(position) }, set: { cursor = Int($0) }),
                   in: 0...Double(max(1, run.samples.count - 1)), step: 1)
                .disabled(run.samples.count < 2).accessibilityLabel("Recorded sample")
            Button { cursor = position + 1 } label: { Image(systemName: "chevron.right") }.disabled(position >= run.samples.count - 1)
            Button("Latest") { cursor = nil }.disabled(cursor == nil)
        }.controlSize(.small)
    }

    private var changes: some View {
        let baseline = run.samples.firstIndex { !$0.missed }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(run.samples.indices.reversed(), id: \.self) { i in
                    let sample = run.samples[i]
                    let prior = i == 0 ? run.started : run.samples[i - 1].date
                    let gap = sample.date.timeIntervalSince(prior) > ActivityRun.interval * 3
                    if i == baseline || gap || sample.missed || !sample.added.isEmpty || !sample.removed.isEmpty {
                        Button {
                            cursor = i
                            tab = .map
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(sample.date.formatted(date: .omitted, time: .standard)).monospacedDigit().foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 5) {
                                    if gap { Text("Gap before this sample").foregroundStyle(.orange) }
                                    if sample.missed { Text("Sample unavailable").foregroundStyle(.orange) }
                                    else if i == baseline { Text("First sample · \(sample.added.count) observed links") }
                                    else {
                                        changeLines(sample.added, prefix: "Seen", color: .activityPort)
                                        changeLines(sample.removed, prefix: "Absent", color: .secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.padding(.vertical, 10).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
    }

    private func changeLines(_ indices: [Int], prefix: String, color: Color) -> some View {
        ForEach(indices, id: \.self) { index in
            let link = run.links[index]
            HStack {
                Text(prefix).foregroundStyle(color).frame(width: 50, alignment: .leading)
                Text("\(link.process.name) (\(String(link.process.pid)))")
                Text(link.kind.transport + " " + link.endpoint).monospaced().foregroundStyle(.secondary)
            }.font(.callout)
        }
    }

    @ViewBuilder private var comparison: some View {
        if let other, let diff = run.difference(from: other) {
            Picker("Compare with", selection: Binding(get: { other.id }, set: { reference = $0 })) {
                ForEach(choices) { choice in
                    let same = run.context != nil && choice.context == run.context
                    Text("\(choice.title) · \(choice.subtitle)\(same ? " · Same IDs" : "")").tag(choice.id)
                }
            }
            Text("Whole runs by process label, transport and endpoint. Labels can overlap. The reference has \(other.successful) successful samples and \(other.coverageGaps) gaps.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                differences(diff.here, title: run.title, color: .activityPort)
                Divider()
                differences(diff.there, title: other.title, color: .activityPeer)
            }
        } else {
            message(run.successful == 0 ? "A comparison needs a successful sample." : "Finish another run to see which ports and peers differed.")
        }
    }

    private func differences(_ links: Set<ActivityLink.Relation>, title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Only in \(title) · \(links.count)").font(.headline).lineLimit(1).foregroundStyle(color)
            if links.isEmpty { message("No unique links observed.") }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(links.sorted { ($0.name, $0.kind.rawValue, $0.endpoint) < ($1.name, $1.kind.rawValue, $1.endpoint) }, id: \.self) { link in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.name).fontWeight(.medium)
                                Text(link.kind.transport + (link.kind.isPeer ? " peer " : " port ") + link.endpoint)
                                    .monospaced().font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func copy() {
        do {
            let comparison = tab == .compare ? other : nil
            let json = try ActivityReport(runs: [run] + (comparison.map { [$0] } ?? []), compare: comparison != nil).json()
            try copyActivityText(json)
            copied = true
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        } catch { store.issue = "Couldn't copy the summary." }
    }
}
