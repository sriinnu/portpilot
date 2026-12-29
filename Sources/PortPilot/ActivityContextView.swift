import SwiftUI

extension ActivityContext {
    var appName: String {
        switch self {
        case .lakshmanaRekha: return "Lakshmana Rekha"
        case .chitragupta: return "Chitragupta"
        }
    }
}

struct ActivityContextView: View {
    let run: ActivityRun
    @ObservedObject var store: ActivityRunStore
    let compare: (UUID) -> Void
    @State private var rekha = true
    @State private var session = ""
    @State private var taskID = ""
    @State private var laneID = ""
    @State private var confirmingRemoval = false
    @State private var copied = false

    private var draft: ActivityContext? {
        let context: ActivityContext
        if rekha {
            guard let id = UUID(uuidString: session) else { return nil }
            context = .lakshmanaRekha(sessionId: id)
        } else {
            context = .chitragupta(taskId: taskID, laneId: laneID)
        }
        return context.isValid ? context : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let context = run.context {
                    linked(context)
                } else if store.saved.contains(run.id) {
                    editor
                } else {
                    Label("Link a saved run", systemImage: "link").font(.headline)
                    Text(run.isLive ? "Finish recording and save this run on your Mac to link a session." :
                            run.successful == 0 ? "A link needs a recording with a successful sample." :
                            "Choose Save on Mac above to link a Rekha session or a Chitragupta task and lane.")
                }
                Divider()
                Label("PortPilot records visible sockets across this Mac. A link can't tell you which sockets a session opened.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
            .disabled(store.busy)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Link a session", systemImage: "link").font(.headline)
                Spacer()
                Button("Paste IDs") {
                    guard let text = NSPasteboard.general.string(forType: .string),
                          let value = ActivityContext(pasted: text) else {
                        store.issue = "Paste a Rekha session UUID or Chitragupta task and lane JSON (up to 4 KB). Nothing changed."
                        return
                    }
                    fill(value)
                }
                .help("Fill the fields from a session UUID, a taskId and laneId pair, or a Chitragupta execution object.")
                let previous = store.runs.filter { $0.context != nil }
                if !previous.isEmpty {
                    Menu("Use IDs from…") {
                        ForEach(previous) { other in
                            if let context = other.context {
                                Button("\(other.title) · \(other.subtitle) · \(context.appName)") { fill(context) }
                            }
                        }
                    }.fixedSize()
                }
            }
            Text("Review the IDs before linking. PortPilot saves them with this run on your Mac. Neither app is contacted.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("App", selection: $rekha) {
                Text("Lakshmana Rekha").tag(true)
                Text("Chitragupta").tag(false)
            }.pickerStyle(.segmented).frame(maxWidth: 350)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                if rekha {
                    GridRow {
                        Text("Session ID")
                        TextField("Managed session UUID", text: $session).accessibilityLabel("Session ID")
                    }
                } else {
                    GridRow {
                        Text("Task ID")
                        TextField("task-…", text: $taskID).accessibilityLabel("Task ID")
                    }
                    GridRow {
                        Text("Lane ID")
                        TextField("lane-…", text: $laneID).accessibilityLabel("Lane ID")
                    }
                }
            }.textFieldStyle(.roundedBorder)
            Text(rekha ? "Use the managed session UUID. Leave out paths and credentials." :
                    "Each ID must start with a letter or digit. Use up to 128 ASCII letters, digits, dots, underscores, colons or hyphens.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Link session") {
                if let draft { Task { await store.setContext(draft, for: run) } }
            }.buttonStyle(.borderedProminent).disabled(draft == nil)
        }
    }

    @ViewBuilder private func linked(_ context: ActivityContext) -> some View {
        HStack {
            Label(context.appName, systemImage: "link").font(.headline)
            Text("Linked manually").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Unlink…") { confirmingRemoval = true }
                .confirmationDialog("Remove this link and keep the recording?", isPresented: $confirmingRemoval,
                                    titleVisibility: .visible) {
                    Button("Unlink session", role: .destructive) {
                        Task { await store.setContext(nil, for: run) }
                    }
                } message: { Text("Copies you've already shared will still contain the IDs.") }
        }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            switch context {
            case .lakshmanaRekha(let id):
                GridRow { Text("Session ID"); Text(id.uuidString).monospaced() }
            case .chitragupta(let task, let lane):
                GridRow { Text("Task ID"); Text(task).monospaced() }
                GridRow { Text("Lane ID"); Text(lane).monospaced() }
            }
            GridRow { Text("Run ID"); Text(run.id.uuidString).monospaced() }
        }.textSelection(.enabled).font(.callout)
        HStack(spacing: 12) {
            Button(copied ? "Copied" : "Copy linked report") {
                Task {
                    do {
                        let json = try await store.linkedSummary(for: run)
                        try copyActivityText(json)
                        copied = true
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    } catch { store.issue = error.localizedDescription }
                }
            }.buttonStyle(.borderedProminent)
            Text("Includes these IDs and this run’s counts and times. Copy summary omits session IDs.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        let related = store.runs.filter { $0.id != run.id && $0.context == context }
        if !related.isEmpty {
            Divider()
            Text("Other runs with these IDs").font(.headline)
            ForEach(related) { other in
                HStack {
                    Text(other.title).lineLimit(1)
                    Text(other.subtitle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Compare") { compare(other.id) }
                }
            }
        }
    }

    private func fill(_ context: ActivityContext) {
        switch context {
        case .lakshmanaRekha(let id):
            rekha = true
            session = id.uuidString
        case .chitragupta(let task, let lane):
            rekha = false
            taskID = task
            laneID = lane
        }
    }
}
