import SwiftUI

struct OfflineProfilesButton: View {
    @State private var showing = false
    var body: some View {
        Button("Manage profiles…") { showing = true }
            .themedSheet(isPresented: $showing) { SiteProfilesView() }
    }
}

struct SiteProfilesView: View {
    var scope = ""
    var route = false
    var policy = SitePolicy()
    var pending = false
    var apply: ((SitePolicy) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [SiteProfile] = []
    @State private var selected: UUID?
    @State private var selectedRule: String?
    @State private var draft: SiteProfile?
    @State private var loading = true
    @State private var failure: String?
    @State private var applying = false
    @State private var deleting = false

    private var current: SiteProfile? { profiles.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Policy profiles", systemImage: "folder").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(loading)
            }
            Text("Prepare rules on this Mac without changing live traffic. Profiles save only names and matching mode. Applying a profile copies its rules to the selected scope.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("New profile…") { draft = SiteProfile(id: UUID(), name: "", policy: SitePolicy()) }
                    .disabled(profiles.count >= SitePolicyArchive.limit)
                Button("Edit…") { draft = current }.disabled(current == nil)
                if policy.valid {
                    Button("Save current as…") { draft = SiteProfile(id: UUID(), name: "", policy: policy) }
                        .disabled(profiles.count >= SitePolicyArchive.limit)
                }
                Spacer()
                Text("\(profiles.count) / \(SitePolicyArchive.limit) profiles").foregroundStyle(.secondary)
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            HStack(spacing: 0) {
                List(profiles, selection: $selected) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1).help(item.name)
                        Text(item.policy.mode == .allow ? "Allow only listed" : "Block listed")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }
                .portPilotSurface(panel: true).frame(width: 210)
                .accessibilityLabel("Saved profiles")
                .onChange(of: selected) { _ in selectedRule = nil }
                Divider()
                if let current {
                    List(current.policy.rules, selection: $selectedRule) { rule in
                        VStack(alignment: .leading) {
                            Text(rule.host).font(.body.monospaced()).textSelection(.enabled).help(rule.host)
                            Text(rule.subdomains ? "Host and subdomains" : "Exact host")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .portPilotSurface(panel: true).accessibilityLabel("Rules in \(current.name)")
                } else {
                    Text(loading ? "Loading…" : "Select a saved profile to review its rules.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            HStack {
                Button("Delete…") { deleting = true }.disabled(current == nil)
                    .confirmationDialog("Delete this saved profile?", isPresented: $deleting, titleVisibility: .visible,
                                        presenting: current) { item in
                        Button("Delete", role: .destructive) {
                            Task { await refresh { try $0.delete(item) } }
                        }
                    } message: { item in
                        Text("Delete \(item.name) from disk. Active rules stay in effect.")
                    }
                Spacer()
                if let apply {
                    Text(scope).lineLimit(1).foregroundStyle(.secondary)
                    Button("Apply…") { applying = true }.disabled(current == nil || pending)
                    .confirmationDialog("Replace the site policy on \(scope)?", isPresented: $applying,
                                        titleVisibility: .visible, presenting: current) { item in
                        Button("Apply profile", role: .destructive) {
                            apply(item.policy)
                            dismiss()
                        }.disabled(pending)
                    } message: { item in
                        let effect = item.policy.mode == .allow ? "Block every unlisted named destination." : "Block the listed sites."
                        Text("\(item.name) · \(effect) Existing exceptions, counters and history will be cleared."
                             + (route ? " Plain HTTP, IP targets and unsupported handshakes will be refused." : " Unnamed sockets skip this check."))
                    }
                } else {
                    Text("Choose a route or connect the filter to apply a profile.").foregroundStyle(.secondary)
                }
            }
        }
        .padding(22).frame(width: 670, height: 480).disabled(loading)
        .interactiveDismissDisabled(loading)
        .task { await refresh() }
        .themedSheet(item: $draft) { item in
            SiteProfileEditor(value: item, original: profiles.first { $0.id == item.id }) { saved in
                Task { await refresh(selecting: saved.id) }
            }
        }
    }

    private func refresh(selecting id: UUID? = nil, _ edit: (@Sendable (SitePolicyArchive) throws -> Void)? = nil) async {
        loading = true
        defer { loading = false }
        do {
            profiles = try await Task.detached {
                let archive = SitePolicyArchive()
                try edit?(archive)
                return try archive.load()
            }.value
            selected = id ?? profiles.first?.id
            failure = nil
        } catch {
            profiles = []
            selected = nil
            failure = error.localizedDescription
        }
    }
}

private struct SiteProfileEditor: View {
    let original: SiteProfile?
    let onSave: (SiteProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var mode: SitePolicy.Mode
    @State private var exact: String
    @State private var children: String
    @State private var saving = false
    @State private var failure: String?

    init(value: SiteProfile, original: SiteProfile?, onSave: @escaping (SiteProfile) -> Void) {
        self.onSave = onSave
        self.original = original
        _name = State(initialValue: value.name)
        _mode = State(initialValue: value.policy.mode)
        _exact = State(initialValue: value.policy.rules.filter { !$0.subdomains }.map(\.host).joined(separator: "\n"))
        _children = State(initialValue: value.policy.rules.filter(\.subdomains).map(\.host).joined(separator: "\n"))
    }

    var body: some View {
        let parsed = Result { try SitePolicy.parse(mode: mode, exact: exact, includingChildren: children) }
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New profile" : "Edit profile").font(.title2.bold())
            HStack {
                TextField("Profile name", text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Profile name")
                Picker("Policy", selection: $mode) {
                    Text("Block listed").tag(SitePolicy.Mode.block)
                    Text("Allow only listed").tag(SitePolicy.Mode.allow)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Text("Enter one ASCII or Punycode hostname per line. Include subdomains covers each name and all its descendants. Omit schemes, paths, ports and wildcards.")
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                column("Exact hosts", text: $exact)
                column("Include subdomains", text: $children)
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            HStack {
                switch parsed {
                case .success(let value):
                    Text("\(value.rules.count) / \(SiteFirewall.limit) names · Saving leaves live policies unchanged.")
                        .foregroundStyle(.secondary)
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let policy = try? parsed.get() else { return }
                    let label = name
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            let saved = try await Task.detached {
                                try SitePolicyArchive().save(policy, name: label, replacing: original)
                            }.value
                            dismiss()
                            onSave(saved)
                        } catch { failure = error.localizedDescription }
                    }
                }.disabled((try? parsed.get()) == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           name.utf8.count > 64).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 615, height: 420)
        .disabled(saving).interactiveDismissDisabled(saving)
    }

    private func column(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            TextEditor(text: text).font(.body.monospaced()).accessibilityLabel(title)
                .portPilotSurface(panel: true)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
        }
    }
}
