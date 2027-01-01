import SwiftUI

/// A one-shot, read-only remote image. There is deliberately no local browser,
/// navigation delegate, persistent credential or clickable target URL.
struct RemotePreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var account = ""
    @State private var token = ""
    @State private var destination: RemoteDestination?
    @State private var work: Task<Void, Never>?
    @State private var image: CGImage?
    @State private var error: String?
    @State private var actualSize = false
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Remote preview", systemImage: "photo").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Cloudflare Browser Run").foregroundStyle(.secondary)
                Button("Done") { clear(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let image {
                HStack {
                    Text("Read-only screenshot").font(.headline)
                    Spacer()
                    Toggle("Actual size", isOn: $actualSize).toggleStyle(.switch)
                    Button("Clear preview") { clear() }
                }
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(width: actualSize ? CGFloat(image.width) : 676)
                        .accessibilityLabel("Remote website screenshot. Text and links are inactive.")
                }
                Text("A screenshot can be misleading. It cannot certify a site or show what it would serve to your Mac.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if work != nil {
                Spacer()
                ProgressView("Waiting for a remote screenshot…").frame(maxWidth: .infinity)
                Spacer()
                Text("Cancel stops waiting. Cloudflare may already have visited the URL.").foregroundStyle(.secondary)
                Button("Cancel request") { clear() }
            } else {
                Text("Cloudflare opens the page in a remote browser. Your Mac receives a single image. Website scripts, downloads and links stay inactive here.")
                    .fixedSize(horizontal: false, vertical: true)
                if let destination {
                    Text("Review the exact URL").font(.headline)
                    ScrollView {
                        Text(verbatim: destination.address).font(.body.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }.padding(10).background(Theme.Surface.groupedFill, in: RoundedRectangle(cornerRadius: 8))
                    if destination.removedParameters {
                        Text("Removed query and fragment. The page may look different.").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Website").font(.headline)
                    SecureField("Paste a public HTTP or HTTPS URL", text: $address)
                        .accessibilityLabel("Website URL")
                    Text("Query and fragment are removed. Avoid private links, sign-in or password-reset URLs.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Your Cloudflare account").font(.headline)
                    SecureField("Account ID", text: $account).accessibilityLabel("Cloudflare account ID")
                    SecureField("Browser Run – Edit API token", text: $token).accessibilityLabel("Browser Run API token")
                    Text("Credentials are used for one request and aren’t saved by PortPilot. Provider usage limits and charges may apply.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if let error { NetworkNotice(message: error) }
                Divider()
                Text("Cloudflare sees your IP and the reviewed URL. The website sees Cloudflare’s IP, but a unique path can still identify you. A visit can trigger an action or follow redirects.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Clear") { clear() }
                    Spacer()
                    if let destination {
                        Button("Send to Cloudflare once") { capture(destination) }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Review URL") { review() }.keyboardShortcut(.defaultAction)
                            .disabled(address.isEmpty || account.isEmpty || token.isEmpty)
                    }
                }
            }
        }
        .padding(22).frame(width: 720, height: 572).background(Theme.Surface.windowBackground)
        .onDisappear { clear() }
    }

    private func review() {
        do {
            let target = try RemoteDestination(address)
            _ = try target.request(account: account, token: token)
            destination = target
            error = nil
            address = ""
        } catch RemoteDestination.Failure.credentials {
            error = "Check your 32-character account ID and API token."
        } catch {
            self.error = "Use a public HTTP or HTTPS domain with a standard port, no login details and no IP literal."
        }
    }

    private func capture(_ target: RemoteDestination) {
        guard work == nil else { return }
        let current = UUID()
        requestID = current
        work = Task { [account, token] in
            defer { if current == requestID { work = nil; destination = nil } }
            do {
                let snapshot = try await RemoteScreenshot.capture(target, account: account, token: token)
                guard !Task.isCancelled, current == requestID else { return }
                image = snapshot
            } catch {
                guard !Task.isCancelled, current == requestID else { return }
                self.error = "No usable screenshot returned. Check Cloudflare access or quota. PortPilot didn’t open the site locally."
            }
        }
        token = ""
        account = ""
    }

    private func clear() {
        requestID = UUID()
        work?.cancel()
        work = nil
        destination = nil
        address = ""
        account = ""
        token = ""
        image = nil
        error = nil
        actualSize = false
    }
}
