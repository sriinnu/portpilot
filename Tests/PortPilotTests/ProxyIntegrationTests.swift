#if canImport(Network)
import Foundation
import Network
import XCTest
@testable import PortManagerLib

/// Only owned ephemeral listeners and 127.0.0.1 clients; no external endpoint.
final class ProxyIntegrationTests: XCTestCase {
    private func eventually(_ predicate: () -> Bool, timeout: TimeInterval = 4,
                            file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(predicate(), file: file, line: line)
    }

    private func start(_ manager: TCPProxyManager, target: LoopbackEcho,
                       policy: ProxyAccessPolicy = .loopback,
                       limit: Int = 64, idle: TimeInterval = 300,
                       inspection: HTTPInspectionMode = .off,
                       transport: InspectionTransport = .plain,
                       targetCertificate: LocalServiceCertificate? = nil) throws -> ProxySession {
        // Reserve an OS-selected loopback port, then release it immediately.
        // A bind race is reported as failure, never redirected to another host.
        let reservation = try LoopbackEcho()
        eventually { reservation.port != nil }
        let port = try XCTUnwrap(reservation.port)
        reservation.stop()
        eventually { reservation.isStopped }
        var ready = false
        var error: String?
        manager.onLog = { if $0.hasPrefix("Proxy listening") { ready = true } }
        manager.onError = { _, message in error = message }
        let session = try manager.startProxy(listenPort: Int(port), targetHost: "127.0.0.1",
                                            targetPort: Int(try XCTUnwrap(target.port)),
                                            accessPolicy: policy, connectionLimit: limit, idleTimeout: idle,
                                            inspection: inspection, transport: transport,
                                            targetCertificate: targetCertificate)
        eventually { ready || error != nil }
        guard ready, error == nil, manager.getSession(id: session.id)?.isActive == true else {
            manager.stopProxy(id: session.id)
            throw NSError(domain: "ProxyIntegrationTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: error ?? "Owned proxy listener did not become ready"])
        }
        return session
    }

    private func client(_ port: Int) -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        connection.start(queue: .main)
        return connection
    }

    func testLoopbackForwardsBytesAndCanStopAndRestart() throws {
        let target = try LoopbackEcho()
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        let session = try start(manager, target: target)
        XCTAssertNil(manager.httpReader(id: session.id).snapshot())
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        let payload = Data("owned-local-fixture".utf8)
        var received: Data?
        connection.receive(minimumIncompleteLength: payload.count, maximumLength: 1024) { data, _, _, _ in received = data }
        connection.send(content: payload, completion: .contentProcessed { _ in })
        eventually { received != nil }
        XCTAssertEqual(received, payload)
        eventually { (manager.getSession(id: session.id)?.bytesForwarded ?? 0) >= UInt64(payload.count * 2) }
        manager.stopProxy(id: session.id)
        XCTAssertNil(manager.getSession(id: session.id))
        let restarted = try start(manager, target: target)
        XCTAssertNotEqual(session.id, restarted.id)
        XCTAssertEqual(manager.getActiveSessions().count, 1)
    }

    func testInspectionRequiresLoopbackFixedTargetAndSeparatePorts() {
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        XCTAssertThrowsError(try manager.startProxy(listenPort: 8000, targetHost: "127.0.0.1",
                                                   targetPort: 8001, transport: .httpsToHTTP))
        XCTAssertThrowsError(try manager.startProxy(listenPort: 8000, targetHost: "127.0.0.1",
                                                   targetPort: 8001, accessPolicy: .allowedCIDRs(["127.0.0.1/32"]),
                                                   inspection: .details, transport: .httpsToHTTPS))
        for (host, port, policy, limit) in [
            ("localhost", 8001, ProxyAccessPolicy.loopback, 64),
            ("127.0.0.1", 8000, .loopback, 64),
            ("127.0.0.1", 8001, .allowedCIDRs(["127.0.0.1/32"]), 64),
            ("127.0.0.1", 8001, .loopback, 65)
        ] {
            XCTAssertThrowsError(try manager.startProxy(listenPort: 8000, targetHost: host, targetPort: port,
                                                       accessPolicy: policy, connectionLimit: limit,
                                                       inspection: .metadata)) { error in
                guard case ProxyError.invalidInspection = error else {
                    XCTFail("Unexpected inspection error: \(error)")
                    return
                }
            }
        }
    }

    #if os(macOS)
    /// Exercise the exact client flow in the UI with only this session's public PEM.
    private func sendHTTPS(to session: ProxySession, trusting certificate: LoopbackCertificate) throws -> (Int32, Data) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let pem = directory.appendingPathComponent("loopback.pem")
        try Data(certificate.pem.utf8).write(to: pem)
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.environment = ["HOME": directory.path]
        process.arguments = ["-q", "--noproxy", "*", "--proto", "=https", "--http1.1", "--max-time", "5",
                             "--silent", "--cacert", pem.path, "--data-binary", "test",
                             "https://127.0.0.1:\(session.listenPort)/orders?page=2"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        eventually({ !process.isRunning }, timeout: 7)
        guard !process.isRunning else { throw URLError(.timedOut) }
        return (process.terminationStatus, output.fileHandleForReading.readDataToEndOfFile())
    }

    func testHTTPSLocalCertificateAndDetailsAreIsolatedToOneSession() throws {
        let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nX-Trace: sample\r\nConnection: close\r\n\r\ndone".utf8)
        let target = try LoopbackEcho(reply: response, requestSuffix: Data("\r\n\r\ntest".utf8))
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll(); target.stop() }
        let session = try start(manager, target: target, inspection: .details, transport: .httpsToHTTP)
        let certificate = try XCTUnwrap(session.certificate)
        XCTAssertLessThanOrEqual(certificate.expires.timeIntervalSinceNow, 24 * 3600)
        XCTAssertFalse(certificate.pem.contains("PRIVATE KEY"))
        let reader = manager.httpReader(id: session.id)
        let other = try LoopbackHTTPS().certificate
        XCTAssertNotEqual(other.der, certificate.der)
        XCTAssertNotEqual(try sendHTTPS(to: session, trusting: other).0, 0)
        XCTAssertEqual(target.requestByteCount, 0)
        XCTAssertTrue(try XCTUnwrap(reader.snapshot()).exchanges.isEmpty)
        let (exit, bytes) = try sendHTTPS(to: session, trusting: certificate)
        XCTAssertEqual(exit, 0)
        XCTAssertEqual(bytes, Data("done".utf8))
        let row = try XCTUnwrap(reader.snapshot()?.exchanges.first)
        XCTAssertNil(row.path)
        XCTAssertEqual(row.status, 200)
        let detail = try XCTUnwrap(manager.httpDetails(id: session.id, exchange: row.id))
        XCTAssertNotNil(detail.clientTLS)
        XCTAssertNil(detail.serviceTLS)
        XCTAssertEqual(detail.request.startLine, "POST /orders?page=2 HTTP/1.1")
        XCTAssertEqual(detail.request.body, Data("test".utf8))
        XCTAssertEqual(detail.response?.headers.first(where: { $0.name == "X-Trace" })?.value, "sample")
        XCTAssertEqual(detail.response?.body, bytes)
        XCTAssertEqual(detail.response?.state, .complete)
        manager.stopProxy(id: session.id)
        XCTAssertNil(manager.httpDetails(id: session.id, exchange: row.id))
        XCTAssertNil(reader.snapshot())
    }

    func testHTTPSUpstreamRejectsUntrustedLocalCertificateWithoutSendingHTTP() throws {
        let target = try LoopbackEcho(respondAfterEOF: true, parameters: LoopbackHTTPS().parameters)
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll(); target.stop() }
        let session = try start(manager, target: target, inspection: .details, transport: .httpsToHTTPS)
        let result = try sendHTTPS(to: session, trusting: XCTUnwrap(session.certificate))
        XCTAssertNotEqual(result.0, 0)
        let reader = manager.httpReader(id: session.id)
        eventually { reader.snapshot()?.gaps[.targetTLS] == 1 }
        XCTAssertTrue(try XCTUnwrap(reader.snapshot()).exchanges.isEmpty)
        XCTAssertEqual(target.acceptedCount, 1)
        XCTAssertEqual(target.requestByteCount, 0)
    }

    func testHTTPSBothDirectionsRequireTheSelectedCertificates() throws {
        let origin = try LoopbackHTTPS()
        let pem = origin.certificate.pem
        let certificate = try LocalServiceCertificate(pem: Data(pem.utf8))
        XCTAssertThrowsError(try LocalServiceCertificate(pem: Data((pem + pem).utf8)))
        XCTAssertThrowsError(try LocalServiceCertificate(pem: Data("invalid".utf8)))
        XCTAssertThrowsError(try LocalServiceCertificate(pem: Data(repeating: 65, count: 32_769)))
        let target = try LoopbackEcho(
            reply: Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\nok\r\n0\r\n\r\n".utf8),
            requestSuffix: Data("\r\n\r\ntest".utf8), parameters: origin.parameters)
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll(); target.stop() }
        let wrong = try LocalServiceCertificate(pem: Data(LoopbackHTTPS().certificate.pem.utf8))
        let first = try start(manager, target: target, inspection: .details,
                              transport: .httpsToHTTPS, targetCertificate: wrong)
        XCTAssertNotEqual(try sendHTTPS(to: first, trusting: XCTUnwrap(first.certificate)).0, 0)
        XCTAssertEqual(target.requestByteCount, 0)
        manager.stopProxy(id: first.id)

        let session = try start(manager, target: target, inspection: .details,
                                transport: .httpsToHTTPS, targetCertificate: certificate)
        let result = try sendHTTPS(to: session, trusting: XCTUnwrap(session.certificate))
        XCTAssertEqual(result.0, 0)
        XCTAssertEqual(result.1, Data("ok".utf8))
        let row = try XCTUnwrap(manager.httpReader(id: session.id).snapshot()?.exchanges.first)
        let details = try XCTUnwrap(manager.httpDetails(id: session.id, exchange: row.id))
        for handshake in [details.clientTLS, details.serviceTLS] {
            let tls = try XCTUnwrap(handshake)
            XCTAssertTrue(["TLS 1.2", "TLS 1.3"].contains(tls.version))
            XCTAssertFalse(tls.cipherSuite.isEmpty)
            XCTAssertEqual(tls.applicationProtocol, "http/1.1")
        }
        XCTAssertEqual(details.request.body, Data("test".utf8))
        XCTAssertEqual(details.response?.body, Data("ok".utf8))
        XCTAssertEqual(details.response?.state, .complete)
        manager.clearHTTPHistory(id: session.id)
        XCTAssertNil(manager.httpDetails(id: session.id, exchange: row.id))
    }
    #endif

    func testHTTPReaderScopeAndUnmodifiedBidirectionalForwarding() throws {
        let request = Data("POST /api/cart?x=sample HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\n\r\ntest".utf8)
        let response = Data("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 4\r\n\r\noops".utf8)
        let target = try LoopbackEcho(respondAfterEOF: true, reply: response)
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        let session = try start(manager, target: target, inspection: .includingPaths)
        let reader = manager.httpReader(id: session.id)
        let local = manager.httpReader(id: session.id, includingPaths: true)
        XCTAssertTrue(try XCTUnwrap(reader.snapshot()).exchanges.isEmpty)
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        var received: Data?
        connection.receive(minimumIncompleteLength: response.count, maximumLength: 4096) { data, _, _, _ in
            received = data
        }
        connection.send(content: request, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in })
        eventually { received != nil && reader.snapshot()?.exchanges.first?.status == 503 }
        XCTAssertEqual(target.lastRequest, request)
        XCTAssertEqual(received, response)
        let entry = try XCTUnwrap(reader.snapshot()?.exchanges.first)
        XCTAssertEqual(entry.method, "POST")
        XCTAssertNil(entry.path)
        XCTAssertEqual(local.snapshot()?.exchanges.first?.path, "/api/cart")
        XCTAssertEqual(local.snapshot()?.exchanges.first?.id, entry.id)
        XCTAssertEqual(manager.networkSnapshot(id: session.id)?.events.first(where: { $0.kind == .admitted })?.connectionID,
                       entry.connectionID)
        manager.clearHTTPHistory(id: session.id)
        XCTAssertEqual(reader.snapshot()?.exchanges.count, 0)
        manager.stopProxy(id: session.id)
        XCTAssertNil(reader.snapshot())
        XCTAssertNil(local.snapshot())
    }

    func testFullCapturePreservesPrivateBytesOnlyInTransitAndOptedInBodies() throws {
        let request = Data(("POST /demo?token=sample-query HTTP/1.1\r\nHost: localhost\r\n" +
                            "Authorization: sample-header\r\nContent-Length: 13\r\n\r\nbody-sentinel").utf8)
        let response = Data(("HTTP/1.1 200 OK\r\nSet-Cookie: sample-cookie\r\n" +
                             "Content-Length: 14\r\n\r\nreply-sentinel").utf8)
        let target = try LoopbackEcho(respondAfterEOF: true, reply: response)
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll(); target.stop() }
        let session = try start(manager, target: target, inspection: .details)
        var logs: [String] = []
        manager.onLog = { logs.append($0) }
        manager.onError = { _, message in logs.append(message) }
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        var received: Data?
        connection.receive(minimumIncompleteLength: response.count, maximumLength: 4096) { data, _, _, _ in
            received = data
        }
        connection.send(content: request, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in })
        eventually { received != nil && manager.getSession(id: session.id)?.activeConnections == 0 }
        XCTAssertEqual(received, response)
        XCTAssertEqual(target.lastRequest, request)
        let row = try XCTUnwrap(manager.httpReader(id: session.id).snapshot()?.exchanges.first)
        XCTAssertNil(row.path)
        let record = try XCTUnwrap(manager.httpDetails(id: session.id, exchange: row.id))
        XCTAssertEqual(record.request.headers.first(where: { $0.name == "Authorization" })?.value, "[redacted]")
        XCTAssertEqual(record.request.body, Data("body-sentinel".utf8))
        XCTAssertEqual(record.response?.headers.first?.value, "[redacted]")
        XCTAssertEqual(record.response?.body, Data("reply-sentinel".utf8))
        XCTAssertFalse(logs.isEmpty)
        XCTAssertFalse(logs.contains { $0.contains("sample-") || $0.contains("sentinel") || $0.contains("/demo") })
    }

    func testOpaqueBytesPassThroughWithInspectionEnabled() throws {
        let target = try LoopbackEcho()
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        let session = try start(manager, target: target, inspection: .metadata)
        let reader = manager.httpReader(id: session.id)
        let bytes = Data([0x16, 0x03, 0x01, 0, 0, 0xff])
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        var received: Data?
        connection.receive(minimumIncompleteLength: bytes.count, maximumLength: 32) { data, _, _, _ in
            received = data
        }
        connection.send(content: bytes, completion: .contentProcessed { _ in })
        eventually { received != nil }
        XCTAssertEqual(received, bytes)
        XCTAssertEqual(reader.snapshot()?.gaps, [.likelyTLS: 1])
        XCTAssertEqual(reader.snapshot()?.exchanges.count, 0)
    }

    #if os(macOS)
    func testMCPRespondsToShortFramesBeforeEOF() throws {
        let input = Pipe(), output = Pipe()
        let ended = expectation(description: "stdio read loop exits at EOF")
        DispatchQueue.global().async {
            var mcp = NetworkMCP(grant: UUID())
            do { try mcp.run(input: input.fileHandleForReading, output: output.fileHandleForWriting) }
            catch { XCTFail("Unexpected stdio error: \(error)") }
            ended.fulfill()
        }
        defer { input.fileHandleForWriting.closeFile(); wait(for: [ended], timeout: 2) }
        for id in 1...2 {
            let line = "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"ping\"}\n"
            try input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 2000) > 0 else { XCTFail("No response until EOF"); return }
            let response = try JSONSerialization.jsonObject(with: output.fileHandleForReading.availableData)
            XCTAssertEqual((response as? [String: Any])?["id"] as? Int, id)
        }
    }

    func testReadOnlyMCPShareRejectsOtherCommandsAndRevokes() throws {
        let target = try LoopbackEcho()
        let manager = TCPProxyManager()
        defer { target.stop(); manager.stopAll() }
        eventually { target.port != nil }
        let session = try start(manager, target: target, inspection: .details)
        let grant = try NetworkGrant(manager: manager, session: session.id)
        defer { grant.revoke() }
        let client = client(session.listenPort)
        defer { client.cancel() }
        client.send(content: Data("GET /private-path HTTP/1.1\r\nHost: loop.test\r\nX-Note: private-value\r\n\r\n".utf8),
                    completion: .contentProcessed { _ in })
        eventually { manager.httpReader(id: session.id).snapshot()?.exchanges.count == 1 }
        try manager.apply(.denySource("192.0.2.1/32"), to: session.id)
        var mcp = NetworkMCP(grant: grant.id)
        func send(_ method: String, _ params: [String: Any] = [:], notification: Bool = false) throws -> String {
            var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if !notification { message["id"] = 1 }
            let response = mcp.reply(try JSONSerialization.data(withJSONObject: message)) ?? Data()
            return String(decoding: response, as: UTF8.self)
        }
        XCTAssertTrue(try send("tools/list").contains("-32002"))
        XCTAssertTrue(try send("initialize", ["protocolVersion": "2025-11-25"]).contains("portpilot-network"))
        XCTAssertEqual(try send("notifications/initialized", notification: true), "")
        XCTAssertTrue(try send("tools/list").contains("readOnlyHint"))
        XCTAssertTrue(try send("tools/call", ["name": "block"]).contains("-32602"))
        let args = ["name": "portpilot_network_summary"]
        XCTAssertTrue(try send("tools/call", ["name": args["name"]!, "arguments": ["path": true]]).contains("-32602"))
        let response = try send("tools/call", args)
        XCTAssertTrue(response.contains("retainedHTTPRequests"))
        XCTAssertTrue(response.contains("ruleAdded"))
        for value in ["private-path", "private-value", "loop.test", "127.0.0.1", "192.0.2.1", session.id.uuidString] {
            XCTAssertFalse(response.contains(value))
        }
        XCTAssertEqual(manager.networkSnapshot(id: session.id)?.policy, .forwarding)
        grant.revoke()
        XCTAssertTrue(try send("tools/call", args).contains("unavailable"))
        let second = try NetworkGrant(manager: manager, session: session.id)
        defer { second.revoke() }
        mcp = NetworkMCP(grant: second.id)
        _ = try send("initialize", ["protocolVersion": "2025-11-25"])
        _ = try send("notifications/initialized", notification: true)
        manager.stopProxy(id: session.id)
        XCTAssertTrue(try send("tools/call", args).contains("unavailable"))
        XCTAssertThrowsError(try NetworkGrant(manager: manager, session: session.id))
    }

    private func startRoute(_ target: LoopbackEcho, manager: TCPProxyManager, gateway: AgentRoute.Gateway = .http) throws -> ProxySession {
        let reserved = try LoopbackEcho()
        eventually { reserved.port != nil }
        let route = try AgentRoute(name: "label; must stay out of commands", gateway: gateway,
                                   port: Int(try XCTUnwrap(reserved.port)), gatewayPort: Int(try XCTUnwrap(target.port)))
        reserved.stop()
        eventually { reserved.isStopped }
        XCTAssertFalse(route.launchPrefix.contains("label"))
        XCTAssertThrowsError(try manager.startProxy(listenPort: route.port, targetHost: "127.0.0.1",
                                                    targetPort: route.gatewayPort, inspection: .details, agentRoute: route))
        let session = try manager.startProxy(listenPort: route.port, targetHost: "127.0.0.1",
                                             targetPort: route.gatewayPort, agentRoute: route)
        eventually { manager.getSession(id: session.id)?.isActive == true }
        return session
    }

    func testSiteRulesStopNamedConnectBeforeGatewayAndAllowSibling() throws {
        let response = Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8)
        let target = try LoopbackEcho(reply: response, requestSuffix: Data("\r\n\r\n".utf8))
        let manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop() }
        eventually { target.port != nil }
        let route = try startRoute(target, manager: manager)
        let proxy = try start(manager, target: target)
        let rule = RelayAction.site(.block(host: "reports.example.test", subdomains: true))
        XCTAssertThrowsError(try manager.apply(rule, to: proxy.id))
        try manager.apply(rule, to: route.id)
        func connect(_ host: String) -> NWConnection {
            let client = self.client(route.listenPort)
            let request = "CONNECT \(host):443 HTTP/1.1\r\nHost: \(host):443\r\n\r\n"
            client.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
            return client
        }
        let denied = connect("v2.REPORTS.example.test")
        defer { denied.cancel() }
        eventually { manager.networkSnapshot(id: route.id)?.sites.blocked == 1 }
        XCTAssertEqual(target.requestByteCount, 0)
        XCTAssertTrue(manager.networkSnapshot(id: route.id)?.events.contains { $0.kind == .siteDenied } == true)
        let sibling = connect("api.example.test")
        defer { sibling.cancel() }
        var received: Data?
        sibling.receive(minimumIncompleteLength: response.count, maximumLength: 1024) { data, _, _, _ in received = data }
        eventually { received == response }
        let expected = Data("CONNECT api.example.test:443 HTTP/1.1\r\nHost: api.example.test:443\r\n\r\n".utf8)
        XCTAssertEqual(target.lastRequest, expected)
        XCTAssertEqual(target.requestByteCount, expected.count)
        try manager.apply(.site(.remove(host: "reports.example.test")), to: route.id)
        let restored = connect("v2.reports.example.test")
        defer { restored.cancel() }
        eventually { target.requestByteCount > expected.count }
        XCTAssertTrue(try XCTUnwrap(manager.networkSnapshot(id: route.id)).sites.rules.isEmpty)
    }

    func testSiteRulesLeaveOpenConnectionsAndOtherRoutesAlone() throws {
        let target = try LoopbackEcho(), other = try LoopbackEcho(), manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop(); other.stop() }
        eventually { target.port != nil && other.port != nil }
        let a = try startRoute(target, manager: manager)
        let b = try startRoute(other, manager: manager)
        let request = Data("CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\n\r\n".utf8)
        func checkEcho(_ connection: NWConnection) {
            var received: Data?
            connection.receive(minimumIncompleteLength: request.count, maximumLength: request.count) { data, _, _, _ in
                received = data
            }
            connection.send(content: request, completion: .contentProcessed { _ in })
            eventually { received == request }
        }
        let existing = client(a.listenPort)
        defer { existing.cancel() }
        checkEcho(existing)
        try manager.apply(.site(.block(host: "example.test", subdomains: false)), to: a.id)
        let sibling = client(b.listenPort), denied = client(a.listenPort)
        defer { sibling.cancel(); denied.cancel() }
        checkEcho(existing)
        checkEcho(sibling)
        denied.send(content: request, completion: .contentProcessed { _ in })
        eventually { manager.networkSnapshot(id: a.id)?.sites.blocked == 1 }
        XCTAssertFalse(try XCTUnwrap(manager.networkSnapshot(id: b.id)).sites.active)
    }

    func testSOCKSSiteBlockSendsOnlyGreetingToGateway() throws {
        let target = try LoopbackEcho(respondAfterEOF: true)
        let manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop() }
        eventually { target.port != nil }
        let route = try startRoute(target, manager: manager, gateway: .socks5)
        try manager.apply(.site(.block(host: "private.test", subdomains: false)), to: route.id)
        let connection = client(route.listenPort)
        defer { connection.cancel() }
        connection.send(content: Data([5,1,0]), completion: .contentProcessed { _ in })
        eventually { target.requestByteCount == 3 }
        var greeting: Data?
        connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { data, _, _, _ in greeting = data }
        target.push(Data([5,0]))
        eventually { greeting == Data([5,0]) }
        let request = Data([5,1,0,3,12]) + Data("private.test".utf8) + Data([1,187])
        connection.send(content: request, completion: .contentProcessed { _ in })
        eventually { manager.networkSnapshot(id: route.id)?.sites.blocked == 1 }
        XCTAssertEqual(target.requestByteCount, 3)
    }

    private func curl(_ session: ProxySession, directPort: UInt16, scheme: String = "http",
                      tunnel: Bool = false) throws -> (Process, Pipe) {
        let args = try XCTUnwrap(session.agentRoute?.launchPrefix).split(separator: " ").map(String.init)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: args[0])
        var command = Array(args.dropFirst()) + ["/usr/bin/curl", "-q", "--silent", "--max-time", "3"]
        if tunnel { command.append("--proxytunnel") }
        process.arguments = command + ["--resolve", "fixture.invalid:\(directPort):127.0.0.1",
                                       "\(scheme)://fixture.invalid:\(directPort)/"]
        process.environment = [:]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, output)
    }

    func testSiteRulesWithStockClientsOnBothRouteTypes() throws {
        let http = try LoopbackEcho(respondAfterEOF: true), socks = try LoopbackEcho(respondAfterEOF: true)
        let direct = try LoopbackEcho(), manager = TCPProxyManager()
        defer { manager.stopAll(); http.stop(); socks.stop(); direct.stop() }
        eventually { http.port != nil && socks.port != nil && direct.port != nil }
        let directPort = try XCTUnwrap(direct.port)
        let a = try startRoute(http, manager: manager)
        let b = try startRoute(socks, manager: manager, gateway: .socks5)
        for route in [a, b] {
            try manager.apply(.site(.block(host: "fixture.invalid", subdomains: false)), to: route.id)
        }
        let (one, _) = try curl(a, directPort: directPort, scheme: "https")
        let (two, _) = try curl(b, directPort: directPort, scheme: "https")
        eventually {
            guard let data = socks.firstPendingRequest, data.count >= 2 else { return !two.isRunning }
            return data.count >= Int(data[1]) + 2
        }
        let greeting = try XCTUnwrap(socks.firstPendingRequest)
        XCTAssertEqual(greeting.first, 5)
        XCTAssertEqual(greeting.count, 2 + Int(try XCTUnwrap(greeting.dropFirst().first)))
        socks.push(Data([5, 0]))
        eventually { !one.isRunning && !two.isRunning }
        for route in [a, b] {
            XCTAssertEqual(manager.networkSnapshot(id: route.id)?.sites.blocked, 1)
        }
        let (plain, _) = try curl(a, directPort: directPort)
        eventually { !plain.isRunning }
        XCTAssertEqual(manager.networkSnapshot(id: a.id)?.sites.unnamed, 1)
        XCTAssertEqual(http.requestByteCount, 0)
        XCTAssertEqual(socks.requestByteCount, greeting.count)
        XCTAssertEqual(direct.acceptedCount, 0)
    }

    func testAllowlistExceptionAndRevocationWithStockClient() throws {
        let target = try LoopbackEcho(reply: Data("HTTP/1.1 403 Forbidden\r\n\r\n".utf8),
                                      requestSuffix: Data("\r\n\r\n".utf8))
        let direct = try LoopbackEcho(), manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop(); direct.stop() }
        eventually { target.port != nil && direct.port != nil }
        let port = try XCTUnwrap(direct.port)
        let route = try startRoute(target, manager: manager)
        func request() throws {
            let (process, _) = try curl(route, directPort: port, scheme: "https")
            eventually { !process.isRunning }
        }
        let policy = SitePolicy(mode: .allow, rules: [.init(host: "elsewhere.invalid", subdomains: false)])
        try manager.apply(.site(.replace(policy)), to: route.id)
        try manager.apply(.site(.recordDecisions(true)), to: route.id)
        try request()
        XCTAssertEqual(target.requestByteCount, 0)
        try manager.apply(.site(.permit(host: "fixture.invalid", minutes: 5)), to: route.id)
        try request()
        let forwarded = target.requestByteCount
        let prefix = Data("CONNECT fixture.invalid:\(port) ".utf8)
        XCTAssertTrue(try XCTUnwrap(target.lastRequest).starts(with: prefix))
        try manager.apply(.site(.revoke(host: "fixture.invalid")), to: route.id)
        try request()
        XCTAssertEqual(target.requestByteCount, forwarded)
        XCTAssertEqual(direct.acceptedCount, 0)
        let sites = try XCTUnwrap(manager.networkSnapshot(id: route.id)?.sites)
        XCTAssertEqual(sites.history.map(\.outcome), [.blocked, .exception, .blocked])
        XCTAssertEqual(sites.blocked, 2)
        try manager.apply(.site(.clear), to: route.id)
        XCTAssertEqual(manager.networkSnapshot(id: route.id)?.sites, SiteFirewall())
    }

    func testFreshTunnelsDeliverResponseOnlyDuringException() throws {
        for gateway in [AgentRoute.Gateway.http, .socks5] {
            let target = try LoopbackEcho(respondAfterEOF: true), direct = try LoopbackEcho()
            let manager = TCPProxyManager()
            defer { manager.stopAll(); target.stop(); direct.stop() }
            eventually { target.port != nil && direct.port != nil }
            let port = try XCTUnwrap(direct.port)
            let route = try startRoute(target, manager: manager, gateway: gateway)
            let host = "fixture.invalid"
            try manager.apply(.site(.block(host: host, subdomains: false)), to: route.id)
            try manager.apply(.site(.recordDecisions(true)), to: route.id)
            for attempt in 0..<3 {
                if attempt == 1 { try manager.apply(.site(.permit(host: host, minutes: 5)), to: route.id) }
                if attempt == 2 { try manager.apply(.site(.revoke(host: host)), to: route.id) }
                let before = target.requestByteCount
                let (client, body) = try curl(route, directPort: port, tunnel: gateway == .http)
                var greeting = 0
                if gateway == .socks5 {
                    eventually {
                        guard target.requestByteCount > before, let data = target.latestRequest,
                              data.count >= 2 else { return false }
                        return data.count == 2 + Int(data[1])
                    }
                    greeting = try XCTUnwrap(target.latestRequest).count
                    target.replyToLatest(Data([5, 0]))
                }
                if attempt == 1 {
                    if gateway == .http {
                        eventually { target.latestRequest?.suffix(4) == Data("\r\n\r\n".utf8) }
                        XCTAssertTrue(try XCTUnwrap(target.latestRequest).starts(with: "CONNECT \(host):\(port) ".utf8))
                        target.replyToLatest(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8))
                    } else {
                        let address = Data([5, 1, 0, 3, UInt8(host.utf8.count)]) + Data(host.utf8)
                            + Data([UInt8(port >> 8), UInt8(truncatingIfNeeded: port)])
                        eventually { target.latestRequest?.dropFirst(greeting) == address }
                        target.replyToLatest(Data([5, 0, 0, 1, 127, 0, 0, 1, 0, 1]))
                    }
                    eventually { target.latestRequest?.range(of: Data("GET / HTTP/1.1\r\n".utf8)) != nil }
                    target.replyToLatest(Data("HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nallowed".utf8))
                }
                eventually { !client.isRunning }
                guard !client.isRunning else { return }
                if attempt == 1 {
                    XCTAssertEqual(client.terminationStatus, 0)
                    XCTAssertEqual(body.fileHandleForReading.readDataToEndOfFile(), Data("allowed".utf8))
                } else {
                    XCTAssertNotEqual(client.terminationStatus, 0)
                    XCTAssertEqual(target.requestByteCount, before + greeting)
                }
                XCTAssertEqual(direct.acceptedCount, 0)
            }
            let sites = try XCTUnwrap(manager.networkSnapshot(id: route.id)?.sites)
            XCTAssertEqual(sites.history.map(\.outcome), [.blocked, .exception, .blocked])
        }
    }

    func testIndependentAgentRoutesWithStockClientsAndOneBlockedListener() throws {
        func gateway(_ label: String) throws -> LoopbackEcho {
            try LoopbackEcho(reply: Data("HTTP/1.1 200 OK\r\nContent-Length: \(label.utf8.count)\r\nConnection: close\r\n\r\n\(label)".utf8),
                             requestSuffix: Data("\r\n\r\n".utf8))
        }
        let uk = try gateway("UK"), jp = try gateway("Japan"), direct = try gateway("direct")
        let manager = TCPProxyManager()
        defer { manager.stopAll(); uk.stop(); jp.stop(); direct.stop() }
        eventually { uk.port != nil && jp.port != nil && direct.port != nil }
        let directPort = try XCTUnwrap(direct.port)
        let a = try startRoute(uk, manager: manager), b = try startRoute(jp, manager: manager)
        let (one, bodyOne) = try curl(a, directPort: directPort), (two, bodyTwo) = try curl(b, directPort: directPort)
        eventually { !one.isRunning && !two.isRunning }
        XCTAssertEqual(bodyOne.fileHandleForReading.readDataToEndOfFile(), Data("UK".utf8))
        XCTAssertEqual(bodyTwo.fileHandleForReading.readDataToEndOfFile(), Data("Japan".utf8))
        try manager.apply(.setPolicy(.blocked), to: a.id)
        let (three, _) = try curl(a, directPort: directPort), (four, bodyFour) = try curl(b, directPort: directPort)
        eventually { !three.isRunning && !four.isRunning }
        XCTAssertNotEqual(three.terminationStatus, 0)
        XCTAssertEqual(bodyFour.fileHandleForReading.readDataToEndOfFile(), Data("Japan".utf8))
        XCTAssertEqual(uk.acceptedCount, 1)
        XCTAssertEqual(jp.acceptedCount, 2)
        XCTAssertEqual(direct.acceptedCount, 0)
        XCTAssertNil(manager.httpReader(id: a.id).snapshot())
        jp.stop()
        eventually { jp.isStopped && manager.networkSnapshot(id: b.id)?.flows.isEmpty == true }
        try manager.apply(.clearEvents, to: b.id)
        let (offline, _) = try curl(b, directPort: directPort)
        eventually { !offline.isRunning && manager.networkSnapshot(id: b.id)?.events.last?.kind == .failed }
        XCTAssertNotEqual(offline.terminationStatus, 0)
        XCTAssertEqual(direct.acceptedCount, 0)
    }

    #endif

    func testUnreachableTargetDoesNotCountQueuedBytes() throws {
        let target = try LoopbackEcho()
        let manager = TCPProxyManager()
        defer { manager.stopAll() }
        eventually { target.port != nil }
        let session = try start(manager, target: target, idle: 1)
        target.stop()
        eventually { target.isStopped }
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        connection.send(content: Data("unforwarded".utf8), completion: .contentProcessed { _ in })
        eventually {
            manager.networkSnapshot(id: session.id)?.events.contains {
                $0.connectionID != nil && [.idle, .failed].contains($0.kind)
            } == true
        }
        let events = try XCTUnwrap(manager.networkSnapshot(id: session.id)).events
        XCTAssertTrue(events.contains { $0.kind == .admitted })
        XCTAssertTrue(events.allSatisfy { $0.bytes == 0 })
        XCTAssertEqual(manager.getSession(id: session.id)?.bytesForwarded, 0)
    }

    func testPauseBothDirectionsAndResumeWithoutOverridingIndividualHold() throws {
        let target = try LoopbackEcho(respondAfterEOF: true)
        let manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop() }
        eventually { target.port != nil }
        let session = try start(manager, target: target)
        let id = session.id
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        eventually { target.acceptedCount == 1 }
        let key = try XCTUnwrap(manager.networkSnapshot(id: id)?.flows.first?.id)
        try manager.apply(.pause(key), to: id)
        try manager.apply(.setPolicy(.paused), to: id)
        var received: Data?
        // Drain both the pushed response and the target's echo before checking byte counts.
        connection.receive(minimumIncompleteLength: 8, maximumLength: 8) { data, _, _, _ in received = data }
        connection.send(content: Data("ping".utf8), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in })
        target.push(Data("pong".utf8))
        let rejected = client(session.listenPort)
        defer { rejected.cancel() }
        eventually { manager.networkSnapshot(id: id)?.events.last?.kind == .policyDenied }
        try manager.apply(.setPolicy(.forwarding), to: id)
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(target.acceptedCount, 1)
        XCTAssertEqual(target.requestByteCount, 0)
        XCTAssertNil(received)
        XCTAssertEqual(manager.getSession(id: id)?.bytesForwarded, 0)
        try manager.apply(.resume(key), to: id)
        eventually { received == Data("pongping".utf8) && target.lastRequest == Data("ping".utf8) }
        eventually { manager.networkSnapshot(id: id)?.flows.isEmpty == true }
        // Four bytes each for the request, the pushed response and the echo after EOF.
        XCTAssertEqual(manager.getSession(id: id)?.bytesForwarded, 12)
        XCTAssertEqual(manager.networkSnapshot(id: id)?.events.last(where: { $0.connectionID == key })?.bytes, 12)
        XCTAssertThrowsError(try manager.apply(.disconnect(key), to: id))
    }

    func testLiveSourceDenyAndListenerBlockDoNotReachTarget() throws {
        let target = try LoopbackEcho()
        let manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop() }
        eventually { target.port != nil }
        let session = try start(manager, target: target)
        let id = session.id
        var clients: [NWConnection] = []
        defer { clients.forEach { $0.cancel() } }
        clients.append(client(session.listenPort))
        eventually { target.acceptedCount == 1 }
        XCTAssertThrowsError(try manager.apply(.denySource("0.0.0.0/0"), to: id))
        XCTAssertThrowsError(try manager.apply(.denySource("example.invalid"), to: id))
        try manager.apply(.denySource("127.0.0.1/32"), to: id)
        XCTAssertTrue(try XCTUnwrap(manager.networkSnapshot(id: id)).flows.isEmpty)
        clients.append(client(session.listenPort))
        eventually { manager.networkSnapshot(id: id)?.events.last?.kind == .sourceDenied }
        try manager.apply(.allowSource("127.0.0.1/32"), to: id)
        clients.append(client(session.listenPort))
        eventually { target.acceptedCount == 2 }
        try manager.apply(.setPolicy(.blocked), to: id)
        XCTAssertEqual(manager.getSession(id: id)?.activeConnections, 0)
        clients.append(client(session.listenPort))
        eventually { manager.networkSnapshot(id: id)?.events.last?.kind == .policyDenied }
        XCTAssertEqual(target.acceptedCount, 2)
        try manager.apply(.clearEvents, to: id)
        XCTAssertTrue(try XCTUnwrap(manager.networkSnapshot(id: id)).events.isEmpty)
        XCTAssertEqual(manager.networkSnapshot(id: id)?.policy, .blocked)
        try manager.apply(.recordEvents(false), to: id)
        try manager.apply(.setPolicy(.forwarding), to: id)
        clients.append(client(session.listenPort))
        eventually { target.acceptedCount == 3 && manager.networkSnapshot(id: id)?.flows.first?.targetReady == true }
        let current = try XCTUnwrap(manager.networkSnapshot(id: id))
        XCTAssertFalse(current.recording)
        XCTAssertTrue(current.events.isEmpty)
        try manager.apply(.recordEvents(true), to: id)
        try manager.apply(.disconnect(try XCTUnwrap(current.flows.first?.id)), to: id)
        XCTAssertEqual(manager.networkSnapshot(id: id)?.events.map(\.kind), [.disconnected])
        manager.stopProxy(id: id)
        XCTAssertNil(manager.networkSnapshot(id: id))
        XCTAssertThrowsError(try manager.apply(.setPolicy(.forwarding), to: id))
    }

    func testPausedFlowExpiresAndEventsAreBounded() throws {
        let target = try LoopbackEcho()
        let manager = TCPProxyManager()
        defer { manager.stopAll(); target.stop() }
        eventually { target.port != nil }
        let session = try start(manager, target: target, limit: 1, idle: 1)
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        eventually { target.acceptedCount == 1 }
        for _ in 0..<130 {
            try manager.apply(.setPolicy(.paused), to: session.id)
            try manager.apply(.setPolicy(.forwarding), to: session.id)
        }
        try manager.apply(.setPolicy(.paused), to: session.id)
        eventually { manager.networkSnapshot(id: session.id)?.events.last?.kind == .idle }
        let snapshot = try XCTUnwrap(manager.networkSnapshot(id: session.id))
        XCTAssertTrue(snapshot.flows.isEmpty)
        XCTAssertEqual(snapshot.events.count, 256)
        XCTAssertGreaterThan(snapshot.evicted, 0)
    }

    func testDeniedPeerDoesNotOpenTargetConnection() throws {
        let target = try LoopbackEcho()
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        // Test-only bind restriction keeps custom-policy admission on loopback.
        let session = try start(manager, target: target, policy: .allowedCIDRs(["192.0.2.1/32"]))
        var rejected = false
        manager.onLog = { if $0.hasPrefix("Rejected proxy client") { rejected = true } }
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        eventually { rejected }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(target.acceptedCount, 0)
        XCTAssertEqual(manager.getSession(id: session.id)?.activeConnections, 0)
    }

    func testHalfClosedRequestReceivesResponseBeforeCleanup() throws {
        try verifyHalfClosedResponse(separateResponseEOF: false)
    }

    func testHalfClosedRequestReceivesResponseWithSeparateEOF() throws {
        try verifyHalfClosedResponse(separateResponseEOF: true)
    }

    private func verifyHalfClosedResponse(separateResponseEOF: Bool) throws {
        let target = try LoopbackEcho(respondAfterEOF: true, separateResponseEOF: separateResponseEOF)
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        let session = try start(manager, target: target)
        let connection = client(session.listenPort)
        defer { connection.cancel() }
        let payload = separateResponseEOF
            ? Data(repeating: 0x61, count: 131_073)
            : Data("response-after-request-eof".utf8)
        var proxyLog: [String] = []
        manager.onLog = { proxyLog.append($0) }
        var received = Data()
        var finished = false
        var receiveError: NWError?
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, context, complete, error in
                if let data { received.append(data) }
                receiveError = error
                finished = (complete && context?.isFinal == true) || error != nil
                if !finished { receive() }
            }
        }
        receive()
        connection.send(content: payload, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { error in XCTAssertNil(error) })
        eventually { finished }
        XCTAssertEqual(received, payload, "target received: \(target.requestByteCount); forwarded: \(manager.getSession(id: session.id)?.bytesForwarded ?? 0); receive error: \(String(describing: receiveError)); \(proxyLog.joined(separator: "; "))")
        eventually { manager.getSession(id: session.id)?.activeConnections == 0 }
    }

    func testOccupiedListenerNeverBecomesActive() throws {
        let occupied = try LoopbackEcho()
        defer { occupied.stop() }
        eventually { occupied.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        var failed = false
        var reportedActive = false
        manager.onError = { _, _ in failed = true }
        manager.onSessionUpdated = { reportedActive = reportedActive || $0.isActive }
        do {
            let session = try manager.startProxy(listenPort: Int(try XCTUnwrap(occupied.port)),
                                                targetHost: "127.0.0.1", targetPort: 9)
            XCTAssertFalse(session.isActive)
            eventually { failed }
            XCTAssertNil(manager.getSession(id: session.id))
        } catch {
            // A synchronous bind rejection is equally valid.
        }
        XCTAssertFalse(reportedActive)
        XCTAssertTrue(manager.getActiveSessions().isEmpty)
        XCTAssertEqual(occupied.acceptedCount, 0)
    }

    func testConnectionLimitAndIdleCleanup() throws {
        let target = try LoopbackEcho()
        defer { target.stop() }
        eventually { target.port != nil }
        let manager = TCPProxyManager(loopbackOnlyForTesting: true)
        defer { manager.stopAll() }
        let session = try start(manager, target: target, limit: 1, idle: 1)
        let first = client(session.listenPort)
        defer { first.cancel() }
        eventually { target.acceptedCount == 1 }
        var rejected = false
        manager.onLog = { if $0.hasPrefix("Rejected proxy client") { rejected = true } }
        let second = client(session.listenPort)
        defer { second.cancel() }
        eventually { rejected }
        XCTAssertEqual(target.acceptedCount, 1)
        XCTAssertEqual(manager.getSession(id: session.id)?.activeConnections, 1)
        eventually { manager.getSession(id: session.id)?.activeConnections == 0 }
        let third = client(session.listenPort)
        defer { third.cancel() }
        eventually { target.acceptedCount == 2 }
    }
}

private final class LoopbackEcho {
    private let listener: NWListener
    private var accepted: [NWConnection] = []
    private var isReady = false
    private let respondAfterEOF: Bool
    private let separateResponseEOF: Bool
    private let reply: Data?
    private let requestSuffix: Data?
    private(set) var lastRequest: Data?
    private var requests: [ObjectIdentifier: Data] = [:]
    private(set) var requestByteCount = 0
    private(set) var isStopped = false
    var port: UInt16? {
        guard isReady, let port = listener.port?.rawValue, port > 0 else { return nil }
        return port
    }
    var acceptedCount: Int { accepted.count }
    var firstPendingRequest: Data? { accepted.first.flatMap { requests[ObjectIdentifier($0)] } }
    var latestRequest: Data? { accepted.last.flatMap { requests[ObjectIdentifier($0)] } }

    func replyToLatest(_ data: Data) {
        accepted.last?.send(content: data, completion: .contentProcessed { _ in })
    }

    func push(_ data: Data) {
        accepted.first?.send(content: data, completion: .contentProcessed { _ in })
    }

    init(respondAfterEOF: Bool = false, separateResponseEOF: Bool = false, reply: Data? = nil,
         requestSuffix: Data? = nil, parameters: NWParameters = .tcp) throws {
        self.respondAfterEOF = respondAfterEOF
        self.separateResponseEOF = separateResponseEOF
        self.reply = reply
        self.requestSuffix = requestSuffix
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state { self?.isReady = true }
            if case .cancelled = state { self?.isStopped = true }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.accepted.append(connection)
            connection.start(queue: .main)
            self.echo(connection)
        }
        listener.start(queue: .main)
    }

    private func echo(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, context, contextComplete, error in
            guard let self else { return }
            let complete = contextComplete && context?.isFinal == true
            if self.respondAfterEOF || self.requestSuffix != nil {
                let key = ObjectIdentifier(connection)
                if let data {
                    self.requests[key, default: Data()].append(data)
                    self.requestByteCount += data.count
                }
                if complete || requestSuffix.map({ self.requests[key]?.suffix($0.count) == $0 }) == true {
                    if self.separateResponseEOF {
                        connection.send(content: self.requests.removeValue(forKey: key) ?? Data(),
                                        contentContext: .defaultStream, isComplete: false,
                                        completion: .contentProcessed { error in
                            guard error == nil else { return }
                            connection.send(content: nil, contentContext: .defaultStream, isComplete: true,
                                            completion: .contentProcessed { _ in })
                        })
                        return
                    }
                    lastRequest = self.requests.removeValue(forKey: key)
                    connection.send(content: reply ?? lastRequest ?? Data(),
                                    contentContext: .finalMessage, isComplete: true,
                                    completion: .contentProcessed { _ in })
                } else if error == nil { self.echo(connection) }
                return
            }
            if let data, !data.isEmpty {
                connection.send(content: data, completion: .contentProcessed { _ in })
            }
            if !complete, error == nil { self.echo(connection) }
        }
    }

    func stop() {
        listener.cancel()
        accepted.forEach { $0.cancel() }
    }
}
#endif
