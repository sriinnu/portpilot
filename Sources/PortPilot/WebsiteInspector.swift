import SwiftUI

struct WebsiteInspector: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = CountryStore()
    @State private var input = ""
    @State private var account = ""
    @State private var token = ""
    @State private var registration = false
    @State private var target: RemoteDestination?
    @State private var problem: String?
    @State private var report: WebsiteReport?
    @State private var sample = false
    @State private var offline = false
    @State private var preview = false
    @State private var job: Task<Void, Never>?
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Website Inspector", systemImage: "globe").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if target != nil || report != nil {
                    Button(job == nil ? "Start over" : "Stop waiting") { clear() }
                } else {
                    Button("Check spelling…") { offline = true }
                    Button("Remote preview…") { preview = true }
                }
                Button("Done") { clear(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let report {
                WebsiteReportView(report: report, sample: sample)
            } else if job != nil {
                Spacer()
                ProgressView("Waiting for Cloudflare’s remote report…").frame(maxWidth: .infinity)
                Text("Stopping here ends polling. A submitted scan may still run and remain on Cloudflare.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let target { review(target) } else { start }
                        if let problem { NetworkNotice(message: problem) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                }
            }
        }
        .padding(22).frame(width: 812, height: 594)
        .background(Theme.Surface.windowBackground)
        .task { await store.start() }
        .onDisappear { clear() }
        .themedSheet(isPresented: $offline) { LinkCheckView() }
        .themedSheet(isPresented: $preview) { RemotePreviewView() }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Offline until you confirm", systemImage: "lock.fill").foregroundStyle(Theme.paletteAccent)
            Text("Where does this link go?").font(.largeTitle.bold())
            Text("Review the address here first. If you choose to scan, Cloudflare visits the page remotely and reports the connections it observed.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                SecureField("Paste a public website URL", text: $input)
                    .accessibilityLabel("Website URL").onSubmit { prepare() }
                Button("Review URL") { prepare() }.buttonStyle(.borderedProminent).disabled(input.isEmpty)
            }.controlSize(.large)
            privacy
            Divider().padding(.vertical, 4)
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Explore a sample route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.headline)
                    Text("Try the map, redirect chain and SSL certificates with fictional data, entirely offline.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("View sample") { clear(); sample = true; report = .example }
            }.padding(16).background(Theme.Surface.groupedFill, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var privacy: some View {
        Text("Cloudflare sees your IP and the reviewed URL. The website sees the scanner’s IP. A unique path can still identify you or trigger an action. Never submit private or one-time links.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func review(_ destination: RemoteDestination) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send this exact URL to Cloudflare?").font(.title3.bold())
            Text(verbatim: destination.address).font(.body.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if destination.removedParameters {
                Text("Query and fragment removed. The page and redirects may differ.").foregroundStyle(Theme.Status.warning)
            }
            privacy
            Label("Anyone with the unlisted report ID can see the scan, including redirects.", systemImage: "eye")
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Cloudflare URL Scanner").font(.headline)
            HStack {
                SecureField("Account ID", text: $account).accessibilityLabel("Cloudflare account ID")
                SecureField("URL Scanner API token", text: $token).accessibilityLabel("URL Scanner API token")
            }
            Toggle("Also look up registration age through Cloudflare Intel, if available", isOn: $registration)
            Text("Use a token with URL Scanner Write access. Registration needs Intel access. PortPilot keeps credentials in memory for this scan only. Provider limits and charges may apply.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { clear() }
                Spacer()
                Button("Send unlisted scan") { submit(destination) }
                    .buttonStyle(.borderedProminent).disabled(account.isEmpty || token.isEmpty)
            }
        }
    }

    private func prepare() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = text.contains("://") ? text : "https://" + text
        guard let destination = try? RemoteDestination(url), destination.address.utf8.count <= 4096 else {
            problem = "Use a public HTTP or HTTPS domain without credentials or a custom port. IP literals and local names aren’t supported."
            return
        }
        input = ""
        problem = nil
        target = destination
    }

    private func clear() {
        requestID = UUID()
        job?.cancel()
        job = nil
        input = ""
        token = ""
        account = ""
        registration = false
        report = nil
        sample = false
        problem = nil
        target = nil
    }

    private func submit(_ destination: RemoteDestination) {
        guard job == nil, target == destination else { return }
        let id = UUID()
        requestID = id
        problem = nil
        job = Task { @MainActor [account, token, registration, index = store.index] in
            defer { if requestID == id { job = nil } }
            do {
                let value = try await WebsiteScanner.scan(destination, account: account, token: token,
                                                         registration: registration, countries: index)
                guard !Task.isCancelled, requestID == id else { return }
                report = value
            } catch {
                guard !Task.isCancelled, requestID == id else { return }
                switch error as? WebsiteReport.Failure {
                case .credentials: problem = "Check your 32-digit hexadecimal account ID and API token."
                case .denied: problem = "Cloudflare denied access. Check your account and URL Scanner permissions."
                case .limit: problem = "Cloudflare’s request limit was reached."
                case .timeout: problem = "The report wasn’t ready in time. Cloudflare may still finish the scan."
                case .visibility: problem = "Cloudflare didn’t confirm unlisted visibility. Check your account before submitting another scan."
                case .oversized: problem = "The report exceeded the 12 MiB limit."
                default: problem = "Couldn’t verify a complete Cloudflare response. A scan may already exist."
                }
            }
        }
        account = ""
        token = ""
    }
}
