import Foundation
import XCTest
@testable import PortManagerLib
#if canImport(Compression)
import Compression
#endif

final class HTTPDetailTests: XCTestCase {
    private let history = HTTPInspectionBuffer(mode: .details)
    private lazy var observer = HTTP1Observer(history: history)
    private let get = "GET /data?q=two&api_key=example HTTP/1.1\r\nHost: localhost\r\n\r\n"

    private func send(_ line: String, request: Bool, split: Bool = false) {
        if split {
            for byte in line.utf8 { observer.observe(Data([byte]), fromClient: request) }
        } else {
            observer.observe(Data(line.utf8), fromClient: request)
        }
    }

    private func last() throws -> HTTPExchangeDetails {
        let row = try XCTUnwrap(history.snapshot().exchanges.last)
        return try XCTUnwrap(history.details(for: row.id))
    }

    func testSummaryAndPathModesNeverRetainMessages() throws {
        for mode in [HTTPInspectionMode.metadata, .includingPaths] {
            let buffer = HTTPInspectionBuffer(mode: mode)
            let stream = HTTP1Observer(history: buffer)
            stream.observe(Data(get.utf8), fromClient: true)
            stream.observe(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ntest".utf8), fromClient: false)
            let row = try XCTUnwrap(buffer.snapshot(includingPaths: true).exchanges.first)
            XCTAssertEqual(row.path, mode == .includingPaths ? "/data" : nil)
            XCTAssertNil(buffer.details(for: row.id))
        }
    }

    func testChunkedUploadAndResponsePreserveOrderTrailersAndRedactBeforeRead() throws {
        let request = "POST /orders?a=1&%74oken=sample&z=2 HTTP/1.1\r\n" +
            "X-Id: one\r\nX-Id: two\r\ncooKIE: example\r\nProxy-Authorization: sample\r\n" +
            "Transfer-Encoding: chunked\r\n\r\n4;x=1\r\ntest\r\n0\r\nX-Key-Id: 42\r\n\r\n"
        send(request, request: true, split: true)
        let summary = try XCTUnwrap(history.snapshot().exchanges.first)
        XCTAssertNil(summary.path)
        XCTAssertEqual(history.snapshot(includingPaths: true).exchanges.first?.path, "/orders")
        let row = try last()
        XCTAssertEqual(row.request.startLine, "POST /orders?a=1&%74oken=[redacted]&z=2 HTTP/1.1")
        XCTAssertEqual(row.request.headers.map(\.value), ["one", "two", "[redacted]", "[redacted]", "chunked"])
        XCTAssertEqual(row.request.trailers.first?.value, "42")
        XCTAssertEqual(row.request.body, Data("test".utf8))
        XCTAssertEqual(row.request.state, .complete)
        XCTAssertNil(row.response)
        send("HTTP/1.1 103 Early Hints\r\nLink: /item\r\n\r\n", request: false, split: true)
        send("HTTP/1.1 200 OK\r\nSet-Cookie: sample\r\nTransfer-Encoding: chunked\r\n\r\n" +
             "2\r\nab\r\n3\r\ncde\r\n0\r\nX-Token: sample\r\n\r\n", request: false, split: true)
        let result = try last()
        XCTAssertEqual(result.informational.first?.headers.first?.value, "/item")
        XCTAssertEqual(result.response?.headers.first?.value, "[redacted]")
        XCTAssertEqual(result.response?.trailers.first?.value, "[redacted]")
        XCTAssertEqual(result.response?.body, Data("abcde".utf8))
        XCTAssertEqual(result.response?.state, .complete)
        XCTAssertTrue(history.snapshot().gaps.isEmpty)
    }

    func testPipeliningAndInterimResponsesCannotMixBodies() throws {
        send("HEAD /head HTTP/1.1\r\n\r\n" + get + "POST /save HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc", request: true)
        send("HTTP/1.1 200 OK\r\nContent-Length: 999\r\n\r\n" +
             String(repeating: "HTTP/1.1 103 Early Hints\r\n\r\n", count: 6) +
             "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nokHTTP/1.1 204 No Content\r\n\r\n", request: false)
        observer.finish()
        let rows = history.snapshot().exchanges.compactMap { history.details(for: $0.id) }
        XCTAssertEqual(rows.map { $0.request.body }, [Data(), Data(), Data("abc".utf8)])
        XCTAssertEqual(rows.compactMap { $0.response?.body }, [Data(), Data("ok".utf8), Data()])
        XCTAssertEqual(rows.map { $0.informational.count }, [0, 4, 0])
        XCTAssertEqual(rows.map(\.omittedInformational), [0, 2, 0])
        XCTAssertTrue(rows.allSatisfy { $0.response?.state == .complete })
        XCTAssertTrue(history.snapshot().gaps.isEmpty)
    }

    func testCloseDelimitedBodiesNeedAnObservedEndOfStream() throws {
        send(get, request: true)
        send("HTTP/1.0 200 OK\r\n\r\nfirst", request: false)
        XCTAssertEqual(try last().response?.state, .receiving)
        send(" second", request: false)
        observer.endOfStream(fromClient: false)
        XCTAssertEqual(try last().response?.state, .complete)
        XCTAssertEqual(try last().response?.body, Data("first second".utf8))
        observer.finish(clean: false)
        XCTAssertTrue(history.snapshot().gaps.isEmpty)
    }

    func testServiceEOFInterruptsPendingRequestWithoutWaitingForClientEOF() throws {
        send(get, request: true)
        send("HTTP/1.1 100 Continue\r\n\r\n", request: false)
        observer.endOfStream(fromClient: false)
        let row = try XCTUnwrap(history.snapshot().exchanges.first)
        XCTAssertTrue(row.interrupted)
        XCTAssertFalse(row.pending)
        XCTAssertNil(try last().response)
        XCTAssertEqual(history.snapshot().gaps[.incomplete], 1)
        observer.finish()
        XCTAssertEqual(history.snapshot().gaps[.incomplete], 1)
    }

    func testTooManyFieldsStopsCaptureWithoutExposingAPartialHead() {
        send("GET / HTTP/1.1\r\n" + String(repeating: "X-Test: 1\r\n", count: 257) + "\r\n",
             request: true)
        send(get, request: true)
        XCTAssertEqual(history.snapshot().gaps[.limit], 1)
        XCTAssertTrue(history.snapshot().exchanges.isEmpty)
    }

    func testRecognizedCredentialsAreMaskedInQueryAndRedirect() throws {
        send(get, request: true)
        send("HTTP/1.1 302 Found\r\nLocation: /return?code=example&tab=1\r\nX-API-Key: sample\r\n" +
             "Content-Length: 0\r\n\r\n", request: false)
        let record = try last()
        XCTAssertEqual(record.request.startLine, "GET /data?q=two&api_key=[redacted] HTTP/1.1")
        XCTAssertEqual(record.response?.headers.map(\.value), ["/return?code=[redacted]&tab=1", "[redacted]", "0"])
    }

    func testAbruptCloseAndInvalidChunkLeavePartialContentsMarkedIncomplete() throws {
        for framing in ["", "Content-Length: 20\r\n", "Transfer-Encoding: chunked\r\n"] {
            let buffer = HTTPInspectionBuffer(mode: .details)
            let stream = HTTP1Observer(history: buffer)
            let chunked = framing.hasPrefix("Transfer")
            let content = chunked ? "3\r\nabc\r\nnot-hex\r\n" : "abc"
            stream.observe(Data(get.utf8), fromClient: true)
            stream.observe(Data("HTTP/1.1 200 OK\r\n\(framing)\r\n\(content)".utf8), fromClient: false)
            stream.finish(clean: false)
            let id = try XCTUnwrap(buffer.snapshot().exchanges.first?.id)
            XCTAssertEqual(buffer.details(for: id)?.response?.state, .interrupted)
            XCTAssertEqual(buffer.details(for: id)?.response?.body, Data("abc".utf8))
            XCTAssertEqual(buffer.snapshot().gaps[chunked ? .unsupported : .incomplete], 1)
        }
    }

    func testEarlyResponseDoesNotEndOngoingUpload() throws {
        send("POST /data HTTP/1.1\r\nContent-Length: 6\r\n\r\nabc", request: true)
        send("HTTP/1.1 413 Too Large\r\nContent-Length: 0\r\n\r\n", request: false)
        XCTAssertEqual(try last().request.state, .receiving)
        observer.endOfStream(fromClient: true)
        XCTAssertEqual(try last().request.state, .interrupted)
        XCTAssertEqual(try last().response?.state, .complete)
        XCTAssertEqual(try last().request.body, Data("abc".utf8))
    }

    func testClearDuringBodyDoesNotRestoreContentOrDesynchronizeNextPair() throws {
        send(get, request: true)
        send("HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nabc", request: false)
        let id = try last().id
        history.clear()
        send(get, request: true)
        send("defHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", request: false)
        XCTAssertNil(history.details(for: id))
        XCTAssertEqual(history.snapshot().exchanges.count, 1)
        XCTAssertEqual(try last().response?.body, Data("ok".utf8))
    }

    func testDetailByteBudgetAndCapturePrefixNeverChangeFraming() throws {
        let bytes = Data(repeating: 0xaa, count: HTTPMessageDetail.bodyLimit + 9)
        for _ in 0..<(HTTPInspectionBuffer.bodyBudget / HTTPMessageDetail.bodyLimit + 1) {
            send(get, request: true)
            send("HTTP/1.1 200 OK\r\nContent-Length: \(bytes.count)\r\n\r\n", request: false)
            observer.observe(bytes, fromClient: false)
        }
        let first = try XCTUnwrap(history.snapshot().exchanges.first)
        XCTAssertNil(history.details(for: first.id))
        let body = try XCTUnwrap(try last().response)
        XCTAssertEqual(body.state, .complete)
        XCTAssertEqual(body.body.count, HTTPMessageDetail.bodyLimit)
        XCTAssertEqual(body.bodyByteCount, bytes.count)
        XCTAssertTrue(body.isTruncated)
        XCTAssertTrue(history.snapshot().gaps.isEmpty)
        history.clear()
        send(get, request: true)
        send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", request: false)
        XCTAssertEqual(try last().response?.body, Data("ok".utf8))
    }

    func testBinaryAndTruncatedBodiesStayInspectable() throws {
        send(get, request: true)
        send("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\n", request: false)
        let bytes = Data([0, 255, 0])
        observer.observe(bytes, fromClient: false)
        let preview = HTTPBodyPreview(try XCTUnwrap(try last().response))
        XCTAssertNil(preview.text)
        XCTAssertEqual(preview.bytes, bytes)
        let encoded = previewFor(bytes, encoding: "unknown")
        XCTAssertNotNil(encoded.note)
        XCTAssertEqual(encoded.bytes, bytes)
    }

    func testNestedJSONFallsBackToOriginalTextAndQuotedBracketsDoNotAffectDepth() {
        let nested = String(repeating: "[", count: 33) + "0" + String(repeating: "]", count: 33)
        let nestedPreview = previewFor(Data(nested.utf8), encoding: "identity")
        XCTAssertEqual(nestedPreview.text, nested)
        XCTAssertNil(nestedPreview.prettyJSON)
        let quoted = "[\"" + nested + "\"]"
        XCTAssertNotNil(previewFor(Data(quoted.utf8), encoding: "identity").prettyJSON)
    }

    private func previewFor(_ bytes: Data, encoding: String, truncated: Bool = false) -> HTTPBodyPreview {
        var message = HTTPMessageDetail(startLine: "HTTP/1.1 200 OK",
                                        headers: [.init(name: "Content-Encoding", value: encoding)])
        message.body = bytes
        message.bodyByteCount = bytes.count + (truncated ? 1 : 0)
        message.state = .complete
        return HTTPBodyPreview(message)
    }

    #if canImport(zlib)
    func testGzipDeflateAndInvalidContentNeverRenderPartialJSON() throws {
        for (encoding, base64) in [
            ("gzip", "H4sIAAAAAAAA/6tWyixJzS1Wsoo21DGK1VEqSk1MqVSyKikqTa0FAJJN2Y0cAAAA"),
            ("deflate", "eJyrVsosSc0tVrKKNtQxitVRKkpNTKlUsiopKk2tBQCDMAlf")
        ] {
            let data = try XCTUnwrap(Data(base64Encoded: base64))
            let preview = previewFor(data, encoding: encoding)
            XCTAssertEqual(preview.text, #"{"items":[1,2],"ready":true}"#)
            XCTAssertTrue(preview.prettyJSON?.contains("\n") == true)
            XCTAssertNil(previewFor(data.dropLast(), encoding: encoding).text)
            XCTAssertNil(previewFor(data, encoding: encoding, truncated: true).text)
        }
    }
    #endif

    #if canImport(Compression)
    func testBrotliDecodeHasHardOutputLimit() throws {
        for size in [256, HTTPBodyPreview.decodedLimit + 1] {
            let source = [UInt8](repeating: 65, count: size)
            var buffer = [UInt8](repeating: 0, count: 1024)
            let n = compression_encode_buffer(&buffer, buffer.count, source, source.count, nil, COMPRESSION_BROTLI)
            XCTAssertGreaterThan(n, 0)
            let encoded = Data(buffer.prefix(n))
            let preview = previewFor(encoded, encoding: "br")
            if size > HTTPBodyPreview.decodedLimit {
                XCTAssertNil(preview.text)
                XCTAssertEqual(preview.bytes, encoded)
            } else {
                XCTAssertEqual(preview.bytes, Data(source))
            }
        }
    }
    #endif
}
