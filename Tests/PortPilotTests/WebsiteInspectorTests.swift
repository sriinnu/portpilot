#if os(macOS)
import XCTest
@testable import PortManagerLib

final class WebsiteInspectorTests: XCTestCase {
    typealias Object = WebsiteReport.Object
    typealias Failure = WebsiteReport.Failure
    private let account = String(repeating: "b", count: 32)
    private let exampleToken = UUID().uuidString
    private let id = UUID()
    private var receipt: Object {
        ["uuid": id.uuidString, "visibility": "unlisted", "url": "https://example.org/",
         "api": "https://other.example.org/", "result": "https://unrelated.example.net/"]
    }

    private func data(_ object: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func fixture() -> Object {
        let start = "https://example.org/"
        let end = "https://example.net/welcome?hidden=value#private"
        let redirect: Object = ["url": start, "status": 302, "remoteIPAddress": "1.6.0.1",
                                "remotePort": 443, "securityState": "secure"]
        let tls: Object = ["subjectName": "example.net", "issuer": "Test CA", "protocol": "TLS 1.3",
                           "cipher": "AES_128_GCM", "validFrom": 1767225600, "validTo": 1798761600]
        let reply: Object = ["url": end, "status": 200, "remoteIPAddress": "2001:4860::1",
                             "securityState": "secure", "remotePort": 443, "securityDetails": tls]
        let response: Object = ["response": reply, "geoip": ["city": "Frankfurt", "country": "DE", "region": "HE"],
                                "asn": ["asn": "64501", "org": "Fixture"]]
        let main: Object = ["request": ["type": "Document", "frameId": "parent", "request": ["url": end],
                                         "redirectResponse": redirect] as Object, "response": response]
        let child: Object = ["request": ["type": "Document", "frameId": "child",
                                          "request": ["url": "http://third.example.org/"]] as Object]
        let resource: Object = ["request": ["type": "Script", "frameId": "parent",
                                             "request": ["url": "https://cdn.example.net/"]] as Object]
        let processors: Object = [
            "dns": ["data": [["name": "example.net.", "address": "1.0.0.1"], ["name": "example.net", "address": "2001:4860::1"],
                             ["name": "example.org", "address": "garbage"], ["name": "child.example.net", "address": "1.6.0.5"]]],
            "geoip": ["data": [["ip": "1.6.0.1", "geoip": ["country": "IN"]] as Object,
                               ["ip": "1.0.0.1", "geoip": ["country": "AU"]] as Object]]
        ]
        let task = receipt.merging(["apexDomain": "example.org", "success": true, "time": "2026-12-01T04:30:00.231Z"]) { a, _ in a }
        return ["task": task, "page": ["url": end, "ip": "2001:4860::1", "status": "200"],
                "data": ["requests": [main, child, resource]], "meta": ["processors": processors],
                "verdicts": ["overall": ["hasVerdicts": true, "malicious": true]]]
    }

    private func scan(_ exchange: @escaping WebsiteScanner.Exchange) async throws -> WebsiteReport {
        try await WebsiteScanner.scan(RemoteDestination("https://example.org/?private=yes#secret"),
                                      account: account, token: exampleToken, registration: true,
                                      countries: nil, exchange: exchange, wait: {})
    }

    func testOneReviewedSubmissionAndSameOriginOnly() async throws {
        var requests = [URLRequest]()
        let result = try await scan { [self] request in
            requests.append(request)
            XCTAssertEqual(request.url?.host, "api.cloudflare.com")
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(exampleToken)")
            let base = "/client/v4/accounts/\(account)/"
            switch requests.count {
            case 1:
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, base + "urlscanner/v2/scan")
                let sent = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
                XCTAssertEqual(sent, ["visibility": "Unlisted", "url": "https://example.org/"])
                return (200, try data(receipt))
            case 2, 3:
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, base + "urlscanner/v2/result/" + id.uuidString.lowercased())
                if requests.count == 2 { return (404, try data(["task": receipt])) }
                return (200, try data(fixture()))
            case 4:
                XCTAssertEqual(request.url?.path, base + "intel/whois")
                XCTAssertEqual(request.url?.query, "domain=example.org")
                return (200, try data(["result": ["domain": "example.org", "created_date": "2020-05-04"]]))
            default: throw Failure.failed
            }
        }
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(result.hops.map(\.address), ["https://example.org/", "https://example.net/welcome"])
        XCTAssertEqual(result.hops.map(\.status), [302, 200])
        XCTAssertEqual(result.hops[0].peers.map(\.country), ["IN"])
        XCTAssertNil(result.hops[0].tls?.issuer)
        let final = result.hops[1]
        XCTAssertEqual(final.peers.map(\.observed), [true, false])
        XCTAssertEqual(final.peers.map(\.family), ["IPv6", "IPv4"])
        XCTAssertEqual(final.peers.map(\.country), ["DE", "AU"])
        XCTAssertEqual(final.peers[0].city, "Frankfurt")
        XCTAssertEqual(final.peers[0].asn, "AS64501")
        XCTAssertNil(final.peers[1].network)
        XCTAssertEqual(final.tls?.issuer, "Test CA")
        XCTAssertEqual(final.tls?.end?.timeIntervalSince1970, 1798761600)
        XCTAssertEqual(result.flagged, true)
        XCTAssertEqual(result.findings, ["The page changed host during navigation."])
        XCTAssertFalse(result.incomplete)
        XCTAssertNotNil(result.registered)
        XCTAssertNotNil(result.observedAt)
    }

    func testNoFollowupOnRedirectPublicReceiptOrRateLimit() async throws {
        var publicReceipt = receipt
        publicReceipt["visibility"] = "public"
        for (code, response, error) in [(302, receipt, Failure.failed), (200, publicReceipt, .visibility),
                                        (403, receipt, .denied), (429, receipt, .limit)] {
            var count = 0
            do {
                _ = try await scan { [self] _ in count += 1; return (code, try data(response)) }
                XCTFail("Accepted invalid response")
            } catch let failure as Failure { XCTAssertEqual(error, failure) }
            XCTAssertEqual(count, 1)
        }
    }

    func testConflictingEchoStopsPolling() async throws {
        for suffix in ["?unexpected", "#unexpected", "other"] {
            for stage in [1, 2] {
                var count = 0
                do {
                    _ = try await scan { [self] _ in
                        count += 1
                        var task = receipt
                        if count == stage { task["url"] = "https://example.org/" + suffix }
                        return count == 1 ? (200, try data(task)) : (404, try data(["task": task]))
                    }
                    XCTFail("Accepted conflicting URL")
                } catch let failure as Failure { XCTAssertEqual(failure, .mismatch) }
                XCTAssertEqual(count, stage)
            }
        }
    }

    func testPageMetadataRequiresMatchingPeer() throws {
        let url = "https://example.org/"
        let request: Object = ["request": ["type": "Document", "frameId": "main"],
                               "response": ["response": ["url": url, "remoteIPAddress": "1.1.1.1"]]]
        let object: Object = ["task": receipt, "data": ["requests": [request]],
                              "page": ["url": url, "ip": "8.8.8.8", "country": "US", "city": "Example",
                                       "asn": "64501", "asnname": "Example"]]
        let report = try WebsiteReport.parse(data(object), expected: RemoteDestination(url), countries: nil)
        let peer = try XCTUnwrap(report.hops.last?.peers.first)
        XCTAssertEqual(peer.ip, "1.1.1.1")
        XCTAssertNil(peer.country)
        XCTAssertNil(peer.city)
        XCTAssertNil(peer.asn)
        XCTAssertNil(peer.network)
    }

    func testFailClosedOnMismatchedResult() throws {
        for (field, value) in [("uuid", UUID().uuidString), ("url", "https://different.example.org/"),
                               ("visibility", "public"), ("url", "https://example.org/?secret")] {
            var root = fixture()
            var task = receipt
            task[field] = value
            root["task"] = task
            XCTAssertThrowsError(try WebsiteReport.parse(data(root), expected: RemoteDestination("https://example.org"),
                                                         id: id, countries: nil))
        }
    }

    func testMissingChainAndUnrelatedRegistration() async throws {
        var requests = 0
        let result = try await scan { [self] _ in
            requests += 1
            if requests == 1 { return (200, try data(receipt)) }
            var minimal = fixture()
            minimal["data"] = nil
            var task = receipt
            task["apexDomain"] = "wrong.example.net"
            minimal["task"] = task
            return (200, try data(minimal))
        }
        XCTAssertTrue(result.incomplete)
        XCTAssertNil(result.apex)
        XCTAssertNil(result.registered)
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(result.hops[0].peers.isEmpty)
        XCTAssertNil(result.hops[0].tls)
    }

    func testBoundedPollingAndCancellation() async throws {
        var calls = 0
        do {
            _ = try await scan { [self] _ in
                calls += 1
                return calls == 1 ? (200, try data(receipt)) : (404, try data(["task": receipt]))
            }
            XCTFail("Should time out")
        } catch let error as Failure { XCTAssertEqual(error, .timeout) }
        XCTAssertEqual(calls, 19)
        let task = Task {
            try await WebsiteScanner.scan(RemoteDestination("https://example.org"), account: account, token: "fixture",
                registration: false, countries: nil, exchange: { [self] req in
                    XCTAssertEqual(req.httpMethod, "POST")
                    return (200, try data(receipt))
                }, wait: { throw CancellationError() })
        }
        do { _ = try await task.value; XCTFail("Continued after cancellation") } catch is CancellationError {}
    }

    func testUnavailableIntelLeavesReportIntact() async throws {
        var count = 0
        let result = try await scan { [self] _ in
            count += 1
            if count == 1 { return (200, try data(receipt)) }
            if count == 2 { return (200, try data(fixture())) }
            return (403, Data())
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(result.hops.count, 2)
        XCTAssertNil(result.registered)
    }

    func testRedactionDoesNotCollapseQueryOnlyRedirect() throws {
        var root = fixture()
        let url = "https://example.org/"
        let end = url + "?redirect=private"
        let prior: Object = ["url": url, "status": 301, "remoteIPAddress": "1.6.0.1"]
        let initial: Object = ["request": ["url": url], "type": "Document", "frameId": "main"]
        let next: Object = ["request": ["url": end], "type": "Document", "frameId": "main",
                            "redirectResponse": prior]
        let reply: Object = ["url": end, "status": 200, "remoteIPAddress": "1.0.0.1"]
        root["data"] = ["requests": [["request": initial], ["request": next, "response": ["response": reply]]]]
        root["page"] = ["url": end, "ip": "1.0.0.1"]
        let report = try WebsiteReport.parse(data(root), expected: RemoteDestination(url), id: id, countries: nil)
        XCTAssertEqual(report.hops.map(\.address), [url, url])
        XCTAssertEqual(report.hops.map(\.status), [301, 200])
        XCTAssertEqual(report.hops.map { $0.peers.first?.ip }, ["1.6.0.1", "1.0.0.1"])
    }

    func testReservedAddressesDoNotGetPublicLocationsAndOversizeFails() throws {
        var root = fixture()
        root["data"] = nil
        root["meta"] = nil
        let target = try RemoteDestination("https://example.org/")
        root["page"] = ["url": target.address, "ip": "127.0.0.1", "country": "IN", "city": "Example"]
        let report = try WebsiteReport.parse(data(root), expected: target, id: id, countries: nil)
        let peer = try XCTUnwrap(report.hops.first?.peers.first)
        XCTAssertNil(peer.city)
        XCTAssertNil(peer.country)
        XCTAssertTrue(report.incomplete)
        XCTAssertThrowsError(try WebsiteReport.parse(Data(count: WebsiteReport.maxBytes + 1), expected: target,
                                                     id: id, countries: nil)) { error in
            XCTAssertEqual(error as? Failure, .oversized)
        }
    }

    func testNoDispatchWithUnsafeCredentials() async throws {
        for (name, token) in [(account, "line\nbreak"), ("../", "secret"), (account, "")] {
            do {
                _ = try await WebsiteScanner.scan(RemoteDestination("https://example.org/"),
                    account: name, token: token, registration: false, countries: nil, exchange: { _ in
                        XCTFail("Should not send"); throw Failure.failed
                    }, wait: {})
                XCTFail("Expected credentials failure")
            } catch let error as Failure { XCTAssertEqual(error, .credentials) }
        }
    }
}
#endif
