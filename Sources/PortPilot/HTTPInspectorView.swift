import SwiftUI
import UniformTypeIdentifiers

private extension ProxySession {
    var clientURL: String { "\(transport.usesTLS ? "https" : "http")://127.0.0.1:\(listenPort)" }
    var serviceURL: String { "\(transport.targetUsesTLS ? "https" : "http")://127.0.0.1:\(targetPort)" }
}

struct QuickProxyOptions: View {
    let targetPort: Int
    @ObservedObject var viewModel: PortViewModel
    @State private var inspect = false
    @State private var listenPort = ""
    @State private var mode = HTTPInspectionMode.metadata
    @State private var transport = InspectionTransport.plain
    @State private var targetCertificate: LocalServiceCertificate?
    @State private var chooseCertificate = false
    @State private var certificateError: String?

    private var validPort: Int? {
        guard let port = Int(listenPort), (1...65535).contains(port), port != targetPort else { return nil }
        return port
    }

    var body: some View {
        Picker("Proxy mode", selection: $inspect) {
            Text("Forward TCP").tag(false)
            Text("Inspect HTTP").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        if inspect {
            VStack(alignment: .leading, spacing: 9) {
                Text("Forward to 127.0.0.1:\(String(targetPort))").font(.callout.monospaced())
                HStack {
                    Text("Listen port")
                    TextField("Unused port", text: $listenPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 120)
                }
                if !listenPort.isEmpty && validPort == nil {
                    Text("Use a different port from 1 to 65535.").foregroundStyle(.secondary)
                }
                Picker("Client → service", selection: $transport) {
                    Text("HTTP → HTTP").tag(InspectionTransport.plain)
                    Text("HTTPS → HTTP").tag(InspectionTransport.httpsToHTTP)
                    Text("HTTPS → HTTPS").tag(InspectionTransport.httpsToHTTPS)
                }
                .onChange(of: transport) { _ in
                    targetCertificate = nil
                    certificateError = nil
                }
                if transport.targetUsesTLS { serviceCertificate }
                if transport.usesTLS {
                    Text("PortPilot terminates HTTPS here. Save its public certificate after starting and trust it only in your test client.")
                        .foregroundStyle(.secondary)
                }
                Picker("Capture", selection: $mode) {
                    Text("Summary").tag(HTTPInspectionMode.metadata)
                    Text("Summary + paths").tag(HTTPInspectionMode.includingPaths)
                    Text("Full details").tag(HTTPInspectionMode.details)
                }
                if mode == .details {
                    Label("Includes URLs, headers and bodies in memory. Known credential fields are masked. Bodies and other fields can contain secrets. Up to 1 MiB per body.",
                          systemImage: "eye.trianglebadge.exclamationmark")
                        .foregroundStyle(.orange)
                } else if mode == .includingPaths {
                    Text("Paths may contain private data. Queries, headers and bodies stay out of history.")
                        .foregroundStyle(.orange)
                }
                Text("Only HTTP/1 requests sent to this new loopback port are visible. Use a service and test data you control.")
                    .foregroundStyle(.secondary)
                Button("Start inspection") {
                    guard let port = validPort else { return }
                    viewModel.startProxy(listenPort: port, targetHost: "127.0.0.1", targetPort: targetPort,
                                         inspection: mode, transport: transport, targetCertificate: targetCertificate)
                }
                .disabled(validPort == nil)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            ProxyCreateForm(sourcePort: targetPort, viewModel: viewModel)
        }
    }

    @ViewBuilder private var serviceCertificate: some View {
        Text(targetCertificate == nil
             ? "Validates localhost with system trust. For a self-signed service, choose its public leaf certificate."
             : "Requires the selected localhost certificate for this session.")
            .foregroundStyle(.secondary)
        if targetCertificate == nil {
            Button("Choose service PEM…") { chooseCertificate = true }
                .fileImporter(isPresented: $chooseCertificate, allowedContentTypes: [.portPilotPEM]) { result in
                    do {
                        let url = try result.get()
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard info.isRegularFile == true, let size = info.fileSize,
                              (1...LocalServiceCertificate.maxBytes).contains(size) else {
                            throw ProxyError.invalidServiceCertificate
                        }
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: LocalServiceCertificate.maxBytes + 1) ?? Data()
                        guard data.count == size else { throw ProxyError.invalidServiceCertificate }
                        targetCertificate = try LocalServiceCertificate(pem: data)
                        certificateError = nil
                    } catch {
                        certificateError = ProxyError.invalidServiceCertificate.localizedDescription
                    }
                }
        } else {
            Button("Use system trust") { targetCertificate = nil }
        }
        if let certificateError { Text(certificateError).foregroundStyle(.orange) }
    }
}

private extension UTType {
    static var portPilotPEM: UTType { UTType(filenameExtension: "pem") ?? .plainText }
}

private struct PublicPEM: FileDocument {
    static var readableContentTypes: [UTType] { [.portPilotPEM] }
    let data: Data
    init(_ certificate: LoopbackCertificate) { data = Data(certificate.pem.utf8) }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct HTTPInspectionControls: View {
    let session: ProxySession
    @ObservedObject var viewModel: PortViewModel
    @State private var showRequests = false
    @State private var exportCertificate = false
    @State private var exportError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.isActive {
                Text("Point your client at")
                Text(session.clientURL)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                if let certificate = session.certificate {
                    let name = "PortPilot-\(session.listenPort).pem"
                    Button("Save public certificate…") { exportCertificate = true }
                        .fileExporter(isPresented: $exportCertificate, document: PublicPEM(certificate),
                                      contentType: .portPilotPEM, defaultFilename: name) { result in
                            if case .failure = result { exportError = true } else { exportError = false }
                        }
                    if exportError { Text("Couldn’t save the certificate.").foregroundStyle(.orange) }
                    Text("Public server certificate · expires \(certificate.expires.formatted()). Save a new one after each start.")
                    Text("From the folder containing \(name)")
                    Text("curl -q --noproxy '*' --http1.1 --cacert \(name) \(session.clientURL)/")
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            if !session.isActive {
                Text("Waiting for the listener…").foregroundStyle(.secondary)
            } else if session.inspection == .details {
                Label("Recording headers and bodies in memory", systemImage: "record.circle")
                    .foregroundStyle(.orange)
            } else {
                Text(session.inspection.includesPaths ? "Recording URL paths in memory" : "URL paths hidden")
                    .foregroundStyle(.secondary)
            }
            Button { showRequests = true } label: { Label("Requests", systemImage: "list.bullet.rectangle") }
                .disabled(!session.isActive)
        }
        .font(.caption)
        .themedSheet(isPresented: $showRequests) {
            HTTPInspectorView(source: .relay(session), viewModel: viewModel)
        }
    }
}

/// Open only from an explicit Requests action, never on a background port refresh.
struct PortRequestsView: View {
    let process: PortProcess
    @ObservedObject var viewModel: PortViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: RequestSource?
    @State private var failure: ServiceHTTPSource.Failure?

    private var routes: [ProxySession] {
        viewModel.proxySessions.filter {
            $0.isActive && $0.inspection != .off &&
                (($0.targetHost == "127.0.0.1" && $0.targetPort == process.port) ||
                 ($0.listenPort == process.port && process.pid == Int(getpid())))
        }
    }

    var body: some View {
        ZStack {
            if let source {
                HTTPInspectorView(source: source, viewModel: viewModel)
            } else {
                setup
            }
        }
        .onAppear(perform: connect)
        .onDisappear {
            if case .service(let service) = source { service.disconnect() }
            source = nil
        }
    }

    private func connect() {
        do {
            source = .service(try ServiceHTTPSource(process: process))
        } catch {
            failure = error as? ServiceHTTPSource.Failure ?? .unavailable
            if failure == .unavailable, routes.count == 1, let route = routes.first {
                source = .relay(route)
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Requests", systemImage: "list.bullet.rectangle").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("\(process.command)  ·  PID \(String(process.pid))  ·  TCP :\(String(process.port))")
                .font(.callout.monospaced()).textSelection(.enabled)
            Divider()
            if failure == .staleProcess || failure == .wrongPeer {
                Label("Couldn’t verify this process. Refresh the port list and select the current listener.",
                      systemImage: "exclamationmark.triangle")
            } else {
                Text("No HTTP stream is available for this listener.").font(.headline)
                Text("A server can share requests after TLS. The port list alone can’t reveal HTTPS bodies or earlier requests.")
                    .foregroundStyle(.secondary)
                ForEach(routes) { route in
                    Button("Quick Proxy · \(route.clientURL) → \(route.serviceURL)") { source = .relay(route) }
                }
                if let adapter = Bundle.main.url(forResource: "portpilot-dev", withExtension: "cjs") {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Node development server").font(.headline)
                            Text("Use the bundled helper in your own HTTP/1 server. Keep the existing TLS options, handler and loopback port. For HTTP, use http and {}.")
                            Text("const devServer = require(\(adapter.path.debugDescription))\nconst server = devServer(https, tlsOptions, handler)")
                                .font(.callout.monospaced()).textSelection(.enabled)
                            Text("Start with NODE_ENV=development and bind to 127.0.0.1 or ::1. Select the new PID and click Requests.")
                            Label("Processes in your Mac account can read this feed. Bodies can contain secrets. Use test data.", systemImage: "lock.open")
                                .font(.caption).foregroundStyle(.orange)
                        }.padding(8)
                    }
                }
                Text("For other services, use Overview → Quick Proxy and send test requests through the proxy port.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Try again", action: connect)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 590)
    }
}

enum RequestSource {
    case relay(ProxySession)
    case service(ServiceHTTPSource)

    var relay: ProxySession? {
        if case .relay(let session) = self { return session }
        return nil
    }

    var fullDetails: Bool { (relay?.inspection ?? .details) == .details }

    func read() -> HTTPInspectionSnapshot? {
        switch self {
        case .relay(let session):
            return TCPProxyManager.shared.httpReader(id: session.id, includingPaths: session.inspection.includesPaths).snapshot()
        case .service(let service): return service.reader(includingPaths: true).snapshot()
        }
    }

    func details(_ id: UUID) -> HTTPExchangeDetails? {
        switch self {
        case .relay(let session): return TCPProxyManager.shared.httpDetails(id: session.id, exchange: id)
        case .service(let service): return service.details(for: id)
        }
    }

    func clear() {
        switch self {
        case .relay(let session): TCPProxyManager.shared.clearHTTPHistory(id: session.id)
        case .service(let service): service.clear()
        }
    }
}

struct HTTPInspectorView: View {
    let source: RequestSource
    @ObservedObject var viewModel: PortViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: HTTPInspectionSnapshot?
    @State private var loaded = false
    @State private var errorsOnly = false
    @State private var connection: UUID?
    @State private var highlightedID: UUID?
    @FocusState private var requestsFocused: Bool
    @State private var confirmingStop = false
    @State private var selectedID: UUID?
    @State private var details: HTTPExchangeDetails?
    @State private var search = ""

    init(source: RequestSource, viewModel: PortViewModel, connection: UUID? = nil) {
        self.source = source
        self.viewModel = viewModel
        _connection = State(initialValue: connection)
    }

    private enum Row: Identifiable {
        case request(HTTPExchange), listener(LogEntry)
        var id: UUID {
            switch self {
            case .request(let entry): return entry.id
            case .listener(let event): return event.id
            }
        }
        var date: Date {
            switch self {
            case .request(let entry): return entry.startedAt
            case .listener(let event): return event.timestamp
            }
        }
    }

    private var events: [LogEntry] {
        guard let session = source.relay else { return [] }
        return viewModel.logs.filter {
            $0.portNumber == session.targetPort && $0.listener?.transport.lowercased() == "tcp"
                && $0.timestamp >= session.createdAt && ($0.event == .bound || $0.event == .freed)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    switch source {
                    case .relay(let session):
                        Text(session.transport.usesTLS ? "HTTPS requests" : "HTTP requests").font(.title2.weight(.semibold))
                        Text("Quick Proxy only · \(session.clientURL) → \(session.serviceURL)")
                            .font(.callout.monospaced()).textSelection(.enabled)
                        if source.fullDetails && snapshot != nil {
                            Text("Closing keeps capture running. Stop inspection to discard history.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .service(let service):
                        let process = service.process
                        Text("\(process.command) · Incoming requests").font(.title2.weight(.semibold))
                        Text("PID \(String(process.pid))  ·  TCP :\(String(process.port))  ·  Server-reported HTTP/1")
                            .font(.callout.monospaced()).textSelection(.enabled)
                        Text(service.disconnected ? "Disconnected. Showing retained requests until you close this window."
                             : "Live · Closing disconnects and discards history. Bodies may contain secrets.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let session = source.relay, snapshot != nil {
                    Button("Stop inspection…", role: .destructive) { confirmingStop = true }
                        .confirmationDialog("Stop Quick Proxy on port \(String(session.listenPort))?",
                                            isPresented: $confirmingStop, titleVisibility: .visible) {
                            Button("Stop proxy and discard requests", role: .destructive) {
                                viewModel.stopProxy(id: session.id)
                                details = nil
                                snapshot = nil
                                dismiss()
                            }
                        } message: {
                            Text("Stopping inspection closes this listener and its connections. To keep it running, close the window instead.")
                        }
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let snapshot {
                if let selectedID {
                    detail(sample: snapshot, id: selectedID)
                } else {
                    content(snapshot)
                }
            } else {
                Spacer()
                Text(loaded ? "Inspection ended. Request history is no longer available." : "Reading request history…")
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: source.fullDetails ? 800 : 660, idealWidth: 960,
               minHeight: 500, idealHeight: 650)
        .task {
            while !Task.isCancelled {
                snapshot = source.read()
                loaded = true
                if snapshot == nil { details = nil; return }
                if let selectedID {
                    details = source.details(selectedID)
                }
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            }
        }
    }

    @ViewBuilder private func detail(sample: HTTPInspectionSnapshot, id: UUID) -> some View {
        let row = sample.exchanges.first { $0.id == id }
        HStack {
            Button { selectedID = nil; details = nil } label: { Label("Requests", systemImage: "chevron.left") }
                .keyboardShortcut("[", modifiers: .command)
            if let row {
                Text(row.startedAt.formatted(date: .omitted, time: .standard))
                Text("TCP \(String(row.connectionID.uuidString.prefix(6)))")
                if let ms = row.headerMilliseconds { Text("\(latency(ms)) to headers") }
            }
            Spacer()
            Text("Local capture · bodies may contain secrets").foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
        if let details, details.id == id {
            HTTPExchangeView(details: details, transport: source.relay?.transport, interrupted: row?.interrupted == true).id(id)
        } else {
            Spacer()
            Text("These details expired or were cleared. Newer requests share a 16 MiB body budget.")
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    @ViewBuilder private func content(_ sample: HTTPInspectionSnapshot) -> some View {
        let changes = connection == nil ? events : []
        let connections = sample.connections
        let selected = sample.exchanges.filter { item in
            (!errorsOnly || item.isError || item.interrupted) && (connection == nil || connection == item.connectionID)
                && (search.isEmpty || item.method.localizedCaseInsensitiveContains(search)
                    || item.path?.localizedCaseInsensitiveContains(search) == true
                    || item.status.map { String($0).contains(search) } == true)
        }
        let rows = (selected.map(Row.request) + changes.map(Row.listener)).sorted { $0.date > $1.date }
        let filtering = connection != nil || errorsOnly || !search.isEmpty
        let total = sample.exchanges.count
        let count = total == 1 ? "1 request" : "\(total) requests"
        HStack {
            Text(filtering ? "\(selected.count) of \(count)" : count).font(.headline)
            if sample.evicted > 0 { Text("\(sample.evicted) older omitted").foregroundStyle(.secondary) }
            Spacer()
            if source.fullDetails {
                Text("⌘T filter TCP · ⌘I details").font(.caption).foregroundStyle(.secondary)
            }
            Button("Clear requests") {
                source.clear()
                snapshot = source.read()
                resetFilters()
            }
        }
        HStack {
            NetworkSearchField(label: "Method, path or status", text: $search)
                .frame(maxWidth: 250)
            if let id = connection {
                Button("TCP \(id.uuidString.prefix(6)) ×") { connection = nil }
                    .accessibilityLabel("Remove TCP filter \(id.uuidString.prefix(6))")
                    .help("Show all connections")
            }
            Toggle("Errors only", isOn: $errorsOnly).toggleStyle(.checkbox)
            Button("Reset filters") { resetFilters() }.disabled(!filtering)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("Reset all request filters (⇧⌘R)")
        }
        if !sample.gaps.isEmpty {
            Label(gapText(sample), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if !connections.isEmpty {
            connectionSummary(connections)
        }
        if let latest = changes.last(where: { $0.event == .bound }) {
            comparison(sample, at: latest)
        }
        if selected.isEmpty {
            Text(sample.exchanges.isEmpty ? emptyMessage : "No requests match these filters.")
                .font(.callout).foregroundStyle(.secondary)
        }
        List(rows, selection: $highlightedID) { row in
            HStack(spacing: 10) {
                Text(row.date, format: .dateTime.hour().minute().second().secondFraction(.fractional(3)))
                    .foregroundStyle(.secondary).font(.caption.monospacedDigit())
                switch row {
                case .listener(let event):
                    Label(event.message, systemImage: event.event?.symbol ?? "clock")
                        .lineLimit(1)
                    Spacer()
                    if let pid = event.listener?.pid { Text("PID \(String(pid))").foregroundStyle(.secondary) }
                case .request(let item):
                    request(item)
                }
            }
            .font(.callout)
            .padding(.vertical, 7)
            .accessibilityElement(children: .contain)
        }
        .portPilotSurface(panel: true)
        .listStyle(.plain)
        .focused($requestsFocused)
        .onAppear {
            if highlightedID != nil {
                DispatchQueue.main.async { requestsFocused = true }
            }
        }
        .accessibilityLabel("Requests and listener events")
        Text(source.relay == nil
             ? "Incoming requests appear when the response closes. Timing runs from server dispatch to response headers. Only application headers are reported."
             : "Times run from the first observed request byte to final response headers. Listener changes are sampled independently. Closing this window keeps the proxy running.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func resetFilters() {
        connection = nil
        search = ""
        errorsOnly = false
    }

    private var emptyMessage: String {
        switch source {
        case .service(let service):
            return service.disconnected ? "The stream ended with no retained requests."
                : "Waiting for a completed request. Use the server’s usual address."
        case .relay:
            return "No HTTP/1 requests recorded. Send a request through the proxy port."
        }
    }

    @ViewBuilder private func connectionSummary(_ connections: [HTTPInspectionSnapshot.Connection]) -> some View {
        if let connection, let selected = connections.first(where: { $0.id == connection }) {
            let summary = selected.window
            VStack(alignment: .leading, spacing: 3) {
                Text("TCP \(String(connection.uuidString.prefix(6))) · \(window(summary))").fontWeight(.medium)
                Text("Slowest \(summary.slowestHeaderMilliseconds.map(latency) ?? "—") · \(summary.pending) pending · \(summary.interrupted) incomplete")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
        } else {
            let affected = connections.filter { $0.window.errors > 0 }.count
            Text("Connections with 4xx or 5xx responses  ·  \(affected) / \(connections.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func request(_ item: HTTPExchange) -> some View {
        if item.usesTLS {
            Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("HTTPS").help("HTTPS")
        }
        Text(item.method).font(.callout.monospaced().weight(.medium)).foregroundStyle(Color.accentColor)
        Text(item.path ?? "Path hidden").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        Spacer()
        if let status = item.status, let delay = item.headerMilliseconds {
            Text(String(status)).font(.callout.monospaced().bold())
                .foregroundStyle(item.isError ? Color.red : Color.primary)
            Text(latency(delay)).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
        } else {
            Text(item.interrupted ? "Incomplete" : "Pending").foregroundStyle(.secondary)
        }
        let tcp = String(item.connectionID.uuidString.prefix(6))
        Button(tcp) {
            connection = connection == item.connectionID ? nil : item.connectionID
        }
        .font(.caption.monospaced())
        .buttonStyle(.borderless)
        .accessibilityLabel(connection == nil ? "Filter by TCP connection \(tcp)" : "Show all TCP connections")
        .help(connection == nil ? "Only show requests on this TCP connection" : "Show all TCP connections")
        .keyboardShortcut(highlightedID == item.id ? KeyboardShortcut("t", modifiers: .command) : nil)
        if source.fullDetails {
            let status = item.status.map(String.init) ?? (item.interrupted ? "Incomplete" : "Pending")
            Button("Details") {
                highlightedID = item.id
                details = source.details(item.id)
                selectedID = item.id
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Details for \(item.method) \(item.path ?? "hidden path"), \(status), TCP \(tcp)")
            .keyboardShortcut(highlightedID == item.id ? KeyboardShortcut("i", modifiers: .command) : nil)
        }
    }

    @ViewBuilder private func comparison(_ sample: HTTPInspectionSnapshot, at event: LogEntry) -> some View {
        let result = sample.comparison(at: event.timestamp)
        if result.before.responses > 0 && result.after.responses > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Text("All retained responses around the latest observed bind at \(event.formattedTime)")
                    .font(.caption.weight(.medium))
                HStack(spacing: 16) {
                    Text("Before  \(window(result.before))")
                    Text("After  \(window(result.after))")
                }
                .font(.caption.monospacedDigit())
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func latency(_ ms: Double) -> String {
        ms < 1 ? "<1 ms" : "\(Int(ms.rounded())) ms"
    }

    private func window(_ sample: HTTPInspectionSnapshot.Window) -> String {
        "\(sample.errors)/\(sample.responses) errors · median \(sample.medianHeaderMilliseconds.map(latency) ?? "—")"
    }

    private func gapText(_ sample: HTTPInspectionSnapshot) -> String {
        let labels: [(HTTPInspectionGap, String)] = [
            (.likelyTLS, "likely TLS"), (.unsupported, "unsupported framing"), (.limit, "parser limit"),
            (.incomplete, "incomplete"), (.upgraded, "protocol upgrade"),
            (.clientTLS, "client HTTPS failures"), (.targetTLS, "target HTTPS failures"),
            (.targetUnavailable, "target connection failures"), (.serviceGap, "server reporting gaps")
        ]
        let counts = labels.compactMap { reason, label in sample.gaps[reason].map { "\($0) \(label)" } }
        return "Inspection gaps since start · " + counts.joined(separator: " · ")
    }
}
