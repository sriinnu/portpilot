#if os(macOS)
import Foundation
import XCTest
@testable import PortManagerLib

final class ServiceHTTPTests: XCTestCase {
    func testInvalidServiceRecordsAreCountedAndCannotPoisonHistory() throws {
        let history = HTTPInspectionBuffer(mode: .details)
        func record(method: String = "PUT", target: String = "/v1?token=sample", status: Int = 200,
                    headers: [String] = ["Cookie", "sample"], total: Int = 3) {
            let request = ServiceHTTPEvent.Message(headers: headers, body: Data("abc".utf8), total: total, complete: true)
            let reply = ServiceHTTPEvent.Message(headers: [], body: Data(), total: 0, complete: true)
            let event = ServiceHTTPEvent(port: 4000, connection: UUID(), started: 10000, headerMs: 1.5,
                                         method: method, target: target, version: "1.1", status: status, tls: nil,
                                         request: request, response: reply)
            event.record(in: history)
        }
        record(method: "GET\n")
        record(target: "https://example.invalid/")
        record(status: 700)
        record(headers: ["odd"])
        record(headers: ["X-Test", "a\r\nb"])
        record(total: 1)
        record(total: 10)
        let sample = history.snapshot()
        XCTAssertEqual(sample.gaps[.serviceGap], 6)
        XCTAssertEqual(sample.exchanges.count, 1)
        let row = try XCTUnwrap(sample.exchanges.first)
        XCTAssertNil(row.path)
        XCTAssertEqual(row.headerMilliseconds, 1.5)
        let details = try XCTUnwrap(history.details(for: row.id))
        XCTAssertNil(details.clientTLS)
        XCTAssertTrue(details.request.isTruncated)
        XCTAssertEqual(details.request.headers.first?.value, "[redacted]")
        XCTAssertEqual(details.request.startLine, "PUT /v1?token=[redacted] HTTP/1.1")
    }

    func testCompletedExchangesShareTheBodyBudget() throws {
        let history = HTTPInspectionBuffer(mode: .details)
        let bytes = Data(repeating: 65, count: HTTPMessageDetail.bodyLimit)
        let message = ServiceHTTPEvent.Message(headers: [], body: bytes, total: bytes.count, complete: true)
        for i in 0...8 {
            ServiceHTTPEvent(port: 4000, connection: UUID(), started: Double(i), headerMs: 1.5, method: "PUT",
                             target: "/file", version: "1.1", status: 201, tls: nil, request: message, response: message)
                .record(in: history)
        }
        let rows = history.snapshot().exchanges
        XCTAssertEqual(rows.count, 9)
        XCTAssertNil(history.details(for: try XCTUnwrap(rows.first).id))
        XCTAssertEqual(rows.compactMap { history.details(for: $0.id) }.count, 8)
    }

    func testMissingAndStaleIdentitiesFailBeforeConnecting() {
        for token in [nil, "stale"] {
            let process = PortProcess(port: 4000, protocolName: "tcp", pid: Int(getpid()), user: "test",
                                      command: "fixture", processIdentityToken: token)
            XCTAssertThrowsError(try ServiceHTTPSource(process: process)) {
                XCTAssertEqual($0 as? ServiceHTTPSource.Failure, .staleProcess)
            }
        }
    }

    private func wait(until done: () -> Bool) throws {
        let until = Date().addingTimeInterval(6)
        while !done() {
            if Date() > until { throw URLError(.timedOut) }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func testDirectHTTPSWithUnchangedClientAndOriginalServerCertificate() throws {
        let fm = FileManager.default
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: fm.isExecutableFile) else {
            throw XCTSkip("No local Node executable for the optional service adapter fixture")
        }
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let adapter = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/PortPilot/portpilot-dev.cjs")
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: node)
        fixture.environment = ["HOME": directory.path, "NODE_ENV": "development"]
        fixture.currentDirectoryURL = directory
        fixture.arguments = ["-e", #"""
        const fs = require('node:fs')
        const dev = require(process.argv[1])
        require('node:child_process').execFileSync('/usr/bin/openssl', [
          'req', '-newkey', 'rsa:2048', '-nodes', '-x509', '-days', '1',
          '-subj', '/CN=localhost', '-keyout', 'key.pem', '-out', 'cert.pem'
        ], { stdio: 'ignore' })
        const server = dev(require('node:https'), {
          key: fs.readFileSync('key.pem'), cert: fs.readFileSync('cert.pem')
        }, (req, res) => {
          let body = ''
          req.on('data', chunk => body += chunk)
          req.on('end', () => {
            res.setHeader('Set-Cookie', 'example=fixture')
            res.writeHead(201, { 'X-Reply': 'ok' })
            res.write('received ')
            res.end(body)
          })
        })
        const other = require('node:net').createServer(socket => socket.end())
        server.listen(0, '127.0.0.1', () => {
          const port = server.address().port
          const dir = '/tmp/portpilot-dev-' + process.getuid()
          other.listen(dir + '/' + process.ppid + '-' + port + '.sock', () => fs.writeFileSync('port', String(port)))
        })
        server.on('close', () => other.close())
        process.stdin.on('end', () => server.close()).resume()
        setTimeout(() => server.close(), 20000).unref()
        """#, adapter.path]
        let control = Pipe()
        fixture.standardInput = control
        try fixture.run()
        defer {
            control.fileHandleForWriting.closeFile()
            try? wait { !fixture.isRunning }
        }
        var port: Int?
        try wait {
            if let text = try? String(contentsOf: directory.appendingPathComponent("port"), encoding: .utf8) {
                port = Int(text)
            }
            return port != nil || !fixture.isRunning
        }
        let target = try XCTUnwrap(port)
        let otherPID = Int(getpid())
        let wrongPeer = PortProcess(port: target, protocolName: "tcp", pid: otherPID, user: "test",
                                    command: "fixture", processIdentityToken: PortManager().processIncarnationToken(pid: otherPID))
        XCTAssertThrowsError(try ServiceHTTPSource(process: wrongPeer)) {
            XCTAssertEqual($0 as? ServiceHTTPSource.Failure, .wrongPeer)
        }
        let pid = Int(fixture.processIdentifier)
        let process = PortProcess(port: target, protocolName: "tcp", pid: pid, user: "test",
                                  command: "node", processIdentityToken: PortManager().processIncarnationToken(pid: pid))

        func client(_ body: String) throws {
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.currentDirectoryURL = directory
            curl.environment = ["HOME": directory.path]
            try Data(body.utf8).write(to: directory.appendingPathComponent("request"))
            curl.arguments = ["-q", "--noproxy", "*", "--proto", "=https", "--http1.1", "--max-time", "3",
                              "--cacert", "cert.pem", "--resolve", "localhost:\(target):127.0.0.1",
                              "--data-binary", "@request", "--output", "response", "-H", "Authorization: fixture",
                              "https://localhost:\(target)/orders?api_key=fixture"]
            curl.standardError = FileHandle.nullDevice
            try curl.run()
            try wait { !curl.isRunning }
            XCTAssertEqual(curl.terminationStatus, 0)
            let reply = try Data(contentsOf: directory.appendingPathComponent("response"))
            XCTAssertEqual(reply, Data("received \(body)".utf8))
        }

        try client("earlier")
        let source = try ServiceHTTPSource(process: process)
        let reader = source.reader(includingPaths: true)
        try client("direct")
        try wait { reader.snapshot()?.exchanges.isEmpty == false || source.disconnected }
        let sample = try XCTUnwrap(reader.snapshot())
        XCTAssertTrue(sample.gaps.isEmpty)
        XCTAssertEqual(sample.exchanges.count, 1)
        let row = try XCTUnwrap(sample.exchanges.first)
        XCTAssertTrue(row.usesTLS)
        XCTAssertNil(source.reader().snapshot()?.exchanges.first?.path)
        XCTAssertEqual(row.path, "/orders")
        XCTAssertEqual(row.status, 201)
        XCTAssertEqual(row.method, "POST")
        let details = try XCTUnwrap(source.details(for: row.id))
        XCTAssertNotNil(details.clientTLS)
        XCTAssertEqual(details.request.startLine, "POST /orders?api_key=[redacted] HTTP/1.1")
        XCTAssertTrue(details.request.headers.contains { $0.name == "Authorization" && $0.value == "[redacted]" })
        XCTAssertEqual(details.request.body, Data("direct".utf8))
        let response = try XCTUnwrap(details.response)
        XCTAssertTrue(response.headers.contains { $0.name == "x-reply" && $0.value == "ok" })
        XCTAssertTrue(response.headers.contains { $0.name == "set-cookie" && $0.value == "[redacted]" })
        XCTAssertEqual(response.body, Data("received direct".utf8))
        let large = String(repeating: "A", count: HTTPMessageDetail.bodyLimit + 101)
        try client(large)
        try wait { reader.snapshot()?.exchanges.count == 2 }
        let afterUpload = try XCTUnwrap(reader.snapshot())
        XCTAssertTrue(afterUpload.gaps.isEmpty)
        let upload = try XCTUnwrap(source.details(for: XCTUnwrap(afterUpload.exchanges.last).id))
        XCTAssertEqual(upload.request.bodyByteCount, large.utf8.count)
        XCTAssertEqual(upload.request.body.count, HTTPMessageDetail.bodyLimit)
        XCTAssertEqual(upload.response?.bodyByteCount, large.utf8.count + 9)
        XCTAssertEqual(upload.response?.body.count, HTTPMessageDetail.bodyLimit)
        XCTAssertTrue(upload.request.isTruncated)
        source.clear()
        XCTAssertTrue(try XCTUnwrap(reader.snapshot()).exchanges.isEmpty)
        XCTAssertNil(source.details(for: row.id))
        source.disconnect()
        try client("later")
        XCTAssertNil(reader.snapshot())
    }
}
#endif
