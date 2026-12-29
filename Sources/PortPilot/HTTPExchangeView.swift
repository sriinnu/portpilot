import SwiftUI

struct HTTPExchangeView: View {
    let details: HTTPExchangeDetails
    let transport: InspectionTransport?
    let interrupted: Bool

    var body: some View {
        if transport == nil {
            handshake("Reported by server", details.clientTLS, tls: details.clientTLS != nil)
        } else if let transport, transport.usesTLS {
            HStack(spacing: 16) {
                handshake("Client", details.clientTLS, tls: true)
                handshake("Service", details.serviceTLS, tls: transport.targetUsesTLS)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        HSplitView {
            MessagePane(title: "Request", symbol: "arrow.up.right", message: details.request)
            MessagePane(title: "Response", symbol: "arrow.down.left", message: details.response,
                        informational: details.informational, omitted: details.omittedInformational,
                        interrupted: interrupted)
        }
    }

    private func handshake(_ side: String, _ info: HTTPHandshake?, tls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("\(side) · \(info?.version ?? (tls ? "TLS details unavailable" : "Plain HTTP"))",
                  systemImage: tls ? "lock.fill" : "lock.open")
                .font(.caption.weight(.medium))
            if let info {
                Text([info.cipherSuite, info.applicationProtocol].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MessagePane: View {
    let title: String
    let symbol: String
    let message: HTTPMessageDetail?
    var informational: [HTTPMessageDetail] = []
    var omitted = 0
    var interrupted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if let message {
                    switch message.state {
                    case .receiving: Text("Receiving…").foregroundStyle(.secondary)
                    case .interrupted: Text("Incomplete").foregroundStyle(.orange)
                    case .complete: Image(systemName: "checkmark.circle").accessibilityLabel("Complete")
                    }
                }
            }
            VSplitView {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(informational.indices, id: \.self) { i in
                            head(informational[i])
                            Divider()
                        }
                        if omitted > 0 { Text("\(omitted) interim responses omitted").foregroundStyle(.secondary) }
                        if let message {
                            head(message)
                            if !message.trailers.isEmpty {
                                Divider()
                                Text("Trailers").font(.caption.weight(.semibold))
                                fields(message.trailers)
                            }
                        } else {
                            Text(interrupted ? "No final response headers observed." : "Waiting for final response headers…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .frame(minHeight: 95, idealHeight: 190)
                if let message {
                    MessageBodyView(message: message)
                        .frame(minHeight: 155, idealHeight: 260)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func head(_ message: HTTPMessageDetail) -> some View {
        Text(verbatim: message.startLine).fontWeight(.semibold).foregroundStyle(Color.accentColor)
        fields(message.headers)
    }

    private func fields(_ fields: [HTTPMessageDetail.Field]) -> some View {
        ForEach(fields.indices, id: \.self) { i in
            let field = fields[i]
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: field.name + ":").foregroundStyle(.secondary)
                Text(verbatim: field.value)
            }
        }
    }
}

private struct MessageBodyView: View {
    let message: HTTPMessageDetail
    @State private var preview: HTTPBodyPreview?
    @State private var format = Format.text
    @State private var page = 0

    private enum Format { case text, json, hex }
    private struct Revision: Equatable {
        let length: Int
        let state: HTTPMessageDetail.State
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Body · \(message.bodyByteCount) B").font(.caption.monospacedDigit())
                Spacer()
                if let preview, !preview.bytes.isEmpty {
                    Picker("Format", selection: $format) {
                        if preview.text != nil { Text("Text").tag(Format.text) }
                        if preview.prettyJSON != nil { Text("JSON").tag(Format.json) }
                        Text("Hex").tag(Format.hex)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            if message.isTruncated {
                Text("Truncated · first 1 MiB retained").foregroundStyle(.orange).font(.caption)
            }
            if message.body.isEmpty {
                Text(message.state == .complete ? "Empty body" : "No bytes observed yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let preview {
                if let note = preview.note { Text(verbatim: note).font(.caption).foregroundStyle(.secondary) }
                switch format {
                case .json: BodyText(text: preview.prettyJSON ?? "")
                case .text: BodyText(text: preview.text ?? "")
                case .hex: hex(preview.bytes)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, 6)
        .task(id: Revision(length: message.body.count, state: message.state)) {
            guard !message.body.isEmpty else { return }
            let result = await Task.detached(priority: .userInitiated) { [message] in
                HTTPBodyPreview(message)
            }.value
            guard !Task.isCancelled else { return }
            if result.text == nil { format = .hex }
            else if format == .json && result.prettyJSON == nil { format = .text }
            preview = result
            page = 0
        }
    }

    @ViewBuilder private func hex(_ bytes: Data) -> some View {
        let pageSize = 4096
        let start = page * pageSize
        let end = min(start + pageSize, bytes.count)
        if bytes.count > pageSize {
            HStack {
                Button("Previous") { page -= 1 }.disabled(page == 0)
                Text("\(start + 1)–\(end) of \(bytes.count)").font(.caption.monospacedDigit())
                Button("Next") { page += 1 }.disabled(end == bytes.count)
            }
            .controlSize(.small)
        }
        let lines = stride(from: start, to: end, by: 8).map { offset in
            let hex = bytes[offset..<min(offset + 8, end)].map { String(format: "%02x", $0) }
            return String(format: "%06x   ", offset) + hex.joined(separator: " ")
        }
        BodyText(text: lines.joined(separator: "\n"))
    }
}

/// Keep arbitrary response content inert, including HTML, Markdown and URLs.
private struct BodyText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.isAutomaticLinkDetectionEnabled = false
            view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            view.textContainerInset = NSSize(width: 6, height: 8)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        view.scrollToBeginningOfDocument(nil)
    }
}
