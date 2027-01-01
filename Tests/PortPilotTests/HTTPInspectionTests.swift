import Foundation
import XCTest
@testable import PortManagerLib

final class HTTPInspectionTests: XCTestCase {
    private let get = "GET /cart?secret=ignored HTTP/1.1\r\nHost: localhost\r\nCookie: private\r\n\r\n"
    private let ok = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"

    private func send(_ text: String, _ observer: HTTP1Observer, client: Bool,
                      fragmented: Bool = false, ms: Int = 0) {
        let bytes = Data(text.utf8)
        func feed(_ chunk: Data) {
            observer.observe(chunk, fromClient: client, at: Date(timeIntervalSince1970: Double(ms) / 1000),
                             uptime: UInt64(ms) * 1_000_000)
        }
        if fragmented { for byte in bytes { feed(Data([byte])) } }
        else { feed(bytes) }
    }

    func testMetadataOnlyAndTimeToFinalHeaders() throws {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let observer = HTTP1Observer(history: buffer)
        send("G", observer, client: true, ms: 10)
        send(String(get.dropFirst()), observer, client: true, ms: 15)
        XCTAssertTrue(try XCTUnwrap(buffer.snapshot().exchanges.first).pending)
        send("HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 100 Continue\r\n\r\n", observer, client: false, ms: 19)
        XCTAssertTrue(try XCTUnwrap(buffer.snapshot().exchanges.first).pending)
        send("HTTP/1.1 503 Unavailable\r\nContent-Length: 6\r\n\r\n", observer, client: false, ms: 31)
        send("secret", observer, client: false, ms: 200)
        observer.finish()
        let row = try XCTUnwrap(buffer.snapshot().exchanges.first)
        XCTAssertEqual(row.method, "GET")
        XCTAssertNil(row.path)
        XCTAssertEqual(row.status, 503)
        XCTAssertEqual(row.headerMilliseconds, 21)
        XCTAssertTrue(row.isError)
        XCTAssertTrue(buffer.snapshot().gaps.isEmpty)
    }

    func testPipeliningAndFakeRequestInFixedBody() {
        let buffer = HTTPInspectionBuffer(mode: .includingPaths)
        let observer = HTTP1Observer(history: buffer)
        let post = "POST /api;sid=private HTTP/1.1\r\nContent-Length: \(get.utf8.count)\r\n\r\n" + get
        let head = "HEAD /profile#private HTTP/1.0\r\n\r\n"
        send(post + head + get + get, observer, client: true, fragmented: true)
        send("HTTP/1.1 204 No Content\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 30\r\n\r\n" +
             "HTTP/1.1 304 Not Modified\r\nContent-Length: 50\r\n\r\n" + ok, observer, client: false)
        observer.finish()
        XCTAssertTrue(buffer.snapshot().exchanges.allSatisfy { $0.path == nil })
        let snap = buffer.snapshot(includingPaths: true)
        XCTAssertEqual(Set(snap.exchanges.map(\.connectionID)).count, 1)
        XCTAssertEqual(snap.exchanges.map(\.method), ["POST", "HEAD", "GET", "GET"])
        XCTAssertEqual(snap.exchanges.compactMap(\.path), ["/api", "/profile", "/cart", "/cart"])
        XCTAssertEqual(snap.exchanges.compactMap(\.status), [204, 200, 304, 200])
        XCTAssertTrue(snap.gaps.isEmpty)
    }

    func testChunkBoundariesExtensionsAndTrailersInBothDirections() {
        let headers = "Transfer-Encoding: Chunked\r\n\r\n"
        let chunks = "4;tag=a\r\ntest\r\nA\r\n0123456789\r\n0\r\nX-Trace: hidden\r\n\r\n"
        for fragmented in [true, false] {
            let buffer = HTTPInspectionBuffer(mode: .metadata)
            let observer = HTTP1Observer(history: buffer)
            send("POST / HTTP/1.1\r\n" + headers + chunks + get, observer, client: true, fragmented: fragmented)
            send("HTTP/1.1 201 OK\r\n" + headers + chunks + ok, observer, client: false, fragmented: fragmented)
            observer.finish()
            XCTAssertEqual(buffer.snapshot().exchanges.compactMap(\.status), [201, 200])
            XCTAssertTrue(buffer.snapshot().gaps.isEmpty)
        }
    }

    func testCloseDelimitedResponseSkipsEverythingUntilEOF() {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let observer = HTTP1Observer(history: buffer)
        send(get, observer, client: true)
        send("HTTP/1.0 200 OK\r\n\r\n" + ok, observer, client: false)
        observer.finish()
        XCTAssertEqual(buffer.snapshot().exchanges.count, 1)
        XCTAssertTrue(buffer.snapshot().gaps.isEmpty)
    }

    func testTLSUpgradeUnknownProtocolAndIncompleteAreDistinct() {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let tls = HTTP1Observer(history: buffer)
        tls.observe(Data([0x16, 0x03]), fromClient: true)
        send(get, tls, client: true)
        let other = HTTP1Observer(history: buffer)
        send("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", other, client: true)
        let ws = HTTP1Observer(history: buffer)
        send(get, ws, client: true)
        send("HTTP/1.1 101 Switching Protocols\r\n\r\n" + ok, ws, client: false)
        send(get, ws, client: true)
        let lost = HTTP1Observer(history: buffer)
        send(get, lost, client: true)
        send("HTTP/1.1 20", lost, client: false)
        lost.finish()
        lost.finish()
        let snap = buffer.snapshot()
        XCTAssertEqual(snap.exchanges.count, 2)
        XCTAssertEqual(snap.exchanges.first?.status, 101)
        XCTAssertEqual(snap.exchanges.last?.interrupted, true)
        XCTAssertEqual(snap.gaps, [.likelyTLS: 1, .unsupported: 1, .upgraded: 1, .incomplete: 1])
        buffer.clear()
        XCTAssertTrue(buffer.snapshot().exchanges.isEmpty)
        XCTAssertEqual(buffer.snapshot().gaps, snap.gaps)
    }

    func testAmbiguityAndLimitsDoNotResynchronizeInsidePayloads() {
        for field in ["Content-Length: 0\r\nTransfer-Encoding: chunked", "Content-Length: -1",
                      "Content-Length: 1\r\nContent-Length: 2", "Transfer-Encoding: other",
                      "Bad Field: value", "Content-Length: 9999999999999999999999999999"] {
            let buffer = HTTPInspectionBuffer(mode: .metadata)
            let observer = HTTP1Observer(history: buffer)
            send("POST / HTTP/1.1\r\n\(field)\r\n\r\n" + get, observer, client: true)
            XCTAssertEqual(buffer.snapshot().gaps, [.unsupported: 1])
            XCTAssertTrue(buffer.snapshot().exchanges.isEmpty)
        }
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        send("GET /" + String(repeating: "a", count: 9_000), HTTP1Observer(history: buffer), client: true)
        send("GET / HTTP/1.1\r\n" + String(repeating: "X: abcdefgh\r\n", count: 2_000),
             HTTP1Observer(history: buffer), client: true)
        send(String(repeating: get, count: 17), HTTP1Observer(history: buffer), client: true)
        XCTAssertEqual(buffer.snapshot().gaps, [.limit: 3])
        XCTAssertEqual(buffer.snapshot().exchanges.count, 16)
        XCTAssertTrue(buffer.snapshot().exchanges.allSatisfy(\.interrupted))
    }

    func testHistoryBoundAndClearCannotReattachLateResponses() {
        let buffer = HTTPInspectionBuffer(mode: .includingPaths)
        let slow = HTTP1Observer(history: buffer)
        let fast = HTTP1Observer(history: buffer)
        send(get, slow, client: true)
        for _ in 0...HTTPInspectionBuffer.capacity {
            send(get, fast, client: true)
            send(ok, fast, client: false)
        }
        send("HTTP/1.1 204 No Content\r\n\r\n", slow, client: false)
        XCTAssertEqual(buffer.snapshot().evicted, 2)
        XCTAssertEqual(buffer.snapshot().exchanges.count, HTTPInspectionBuffer.capacity)
        XCTAssertTrue(buffer.snapshot().exchanges.allSatisfy { $0.status == 200 })
        send(get, slow, client: true)
        buffer.clear()
        send(get, fast, client: true)
        send(ok, slow, client: false)
        XCTAssertEqual(buffer.snapshot().evicted, 0)
        XCTAssertEqual(buffer.snapshot().exchanges.count, 1)
        XCTAssertEqual(buffer.snapshot().exchanges.first?.pending, true)
    }

    func testSummarySeparatesConcurrentConnectionsWithTheSameRequest() throws {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let a = HTTP1Observer(history: buffer)
        let b = HTTP1Observer(history: buffer)
        send(get, a, client: true, ms: 1)
        send(get, b, client: true, ms: 2)
        send(ok, b, client: false, ms: 5)
        send("HTTP/1.1 503 Busy\r\nContent-Length: 0\r\n\r\n", a, client: false, ms: 51)
        send(get, b, client: true, ms: 60)
        send(get, a, client: true, ms: 64)
        a.finish()
        let snapshot = buffer.snapshot()
        let connections = snapshot.connections
        XCTAssertEqual(connections.count, 2)
        let first = try XCTUnwrap(connections.first)
        let last = try XCTUnwrap(connections.last)
        XCTAssertEqual(first.id, snapshot.exchanges.last?.connectionID)
        XCTAssertNotEqual(first.id, last.id)
        XCTAssertEqual(first.window.responses, 1)
        XCTAssertEqual(first.window.errors, 1)
        XCTAssertEqual(first.window.interrupted, 1)
        XCTAssertEqual(first.window.pending, 0)
        XCTAssertEqual(first.window.slowestHeaderMilliseconds, 50)
        XCTAssertEqual(last.window.pending, 1)
        XCTAssertEqual(last.window.interrupted, 0)
        XCTAssertEqual(last.window.errors, 0)
        XCTAssertEqual(last.window.medianHeaderMilliseconds, 3)
    }

    func testInvalidChunkStopsOnlyOneDecoderWithoutAddingBodyRows() {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let observer = HTTP1Observer(history: buffer)
        send("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nabXX" + get,
             observer, client: true)
        send(get, observer, client: true)
        XCTAssertEqual(buffer.snapshot().gaps, [.unsupported: 1])
        XCTAssertEqual(buffer.snapshot().exchanges.count, 1)
        XCTAssertTrue(buffer.snapshot().exchanges.allSatisfy(\.interrupted))
    }

    func testComparisonUsesRequestStartAndExcludesPendingOrInterrupted() {
        let buffer = HTTPInspectionBuffer(mode: .metadata)
        let observer = HTTP1Observer(history: buffer)
        for start in [0, 100, 200, 300] {
            send(get, observer, client: true, ms: start)
            if start < 300 {
                let response = start == 200 ? "HTTP/1.1 500 Error\r\nContent-Length: 0\r\n\r\n" : ok
                send(response, observer, client: false, ms: 2 * start + 10)
            }
        }
        let change = buffer.snapshot().comparison(at: Date(timeIntervalSince1970: 0.2))
        XCTAssertEqual(change.before.medianHeaderMilliseconds, 60)
        XCTAssertEqual(change.before.responses, 2)
        XCTAssertEqual(change.after.responses, 1)
        XCTAssertEqual(change.after.errors, 1)
        XCTAssertEqual(change.after.medianHeaderMilliseconds, 210)
    }
}
