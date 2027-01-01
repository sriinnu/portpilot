import SwiftUI

struct LinkCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var preview = false
    @State private var address = ""
    @State private var expected = ""
    @State private var report: LinkInspection?
    @State private var problem: String?
    @FocusState private var entering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Check link", systemImage: "link").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { clear(); preview = true } label: { Label("Remote preview…", systemImage: "photo") }
                    .help("Review a link before sending it to a remote browser")
            }
            Text("Paste a link to inspect its spelling without visiting the site. PortPilot hides the full address and clears it after checking.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Link").fontWeight(.medium)
                SecureField("Paste an HTTP or HTTPS link", text: $address)
                    .focused($entering).accessibilityLabel("Link to check offline")
                    .onChange(of: address) { if !$0.isEmpty { resetResult() } }
                Text("Expected domain (optional)").fontWeight(.medium).padding(.top, 4)
                TextField("example.org", text: $expected)
                    .accessibilityLabel("Expected domain, optional").onChange(of: expected) { _ in resetResult() }
            }.textFieldStyle(.roundedBorder)
            HStack {
                Button("Check offline", action: check).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(address.isEmpty)
                Button("Clear") { clear(); entering = true }
                Spacer()
                Button("Done") { clear(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let problem {
                NetworkNotice(message: problem)
            } else if let result = report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Destination host").foregroundStyle(.secondary)
                        Text(verbatim: result.host).font(.title3.monospaced().bold()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(result.scheme.uppercased())  ·  Port \(String(result.port))")
                        if result.matchesExpected == true {
                            Label("Matches the expected domain or a subdomain.", systemImage: "equal.circle")
                        }
                        if result.warnings.isEmpty {
                            Text("No spelling warnings found. The site could still be fraudulent.")
                        }
                        ForEach(result.warnings, id: \.self) { NetworkNotice(message: $0) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Check the destination before following a link. A familiar name before @ can hide the actual host.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("This check cannot see redirects, verify a certificate or decide if a site is safe. For sensitive accounts, open the official app or use a saved bookmark.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24).frame(width: 520, height: 560).background(Theme.Surface.windowBackground)
        .themedSheet(isPresented: $preview) { RemotePreviewView() }
        .onAppear { entering = true }.onDisappear { clear() }
    }

    private func resetResult() { report = nil; problem = nil }
    private func clear() { address = ""; expected = ""; resetResult() }

    private func check() {
        resetResult()
        defer { address = "" }
        do {
            report = try LinkInspection.check(address, expecting: expected)
        } catch {
            problem = (error as? LinkInspection.Problem)?.rawValue ?? "Could not read the address."
        }
    }
}
