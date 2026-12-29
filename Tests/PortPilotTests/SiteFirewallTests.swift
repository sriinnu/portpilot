import XCTest
@testable import PortManagerLib

final class SiteFirewallTests: XCTestCase {
    func testExactHostAndSubtreeUseDNSLabelBoundaries() throws {
        var sites = SiteFirewall()
        XCTAssertTrue(sites.apply(.block(host: "MeTrics.Example.TeSt.", subdomains: false)))
        XCTAssertTrue(sites.blocks("metrics.EXAMPLE.test", rejectUnnamed: false))
        for host in ["example.test", "a.metrics.example.test", "notmetrics.example.test", "metrics.example.test.evil.test"] {
            XCTAssertFalse(sites.blocks(host, rejectUnnamed: false))
        }
        XCTAssertFalse(sites.apply(.block(host: "metrics.example.test", subdomains: true)))
        XCTAssertTrue(sites.apply(.block(host: "example.test", subdomains: true)))
        XCTAssertTrue(sites.blocks("metrics.example.test", rejectUnnamed: false))
        XCTAssertTrue(sites.blocks("a.metrics.example.test.", rejectUnnamed: false))
        XCTAssertTrue(sites.blocks("EXAMPLE.TEST.", rejectUnnamed: false))
        XCTAssertFalse(sites.blocks("notexample.test", rejectUnnamed: false))
        XCTAssertFalse(sites.blocks("example.test.example.net", rejectUnnamed: false))
        XCTAssertEqual(sites.hits, ["metrics.example.test": 2, "example.test": 2])
        XCTAssertTrue(sites.apply(.remove(host: "METRICS.example.test.")))
        XCTAssertTrue(sites.blocks("metrics.example.test", rejectUnnamed: false))
        XCTAssertTrue(sites.apply(.remove(host: "example.test")))
        XCTAssertFalse(sites.active)
        XCTAssertFalse(sites.blocks("metrics.example.test", rejectUnnamed: false))
    }

    func testMissingAndNumericHostsDistinguishSocketAndTunnelCoverage() {
        var sites = SiteFirewall()
        XCTAssertFalse(sites.blocks(nil, rejectUnnamed: true))
        sites.apply(.block(host: "example.test", subdomains: false))
        for input in [nil, "", "10.0.0.3", "::1", "localhost"] {
            XCTAssertFalse(sites.blocks(input, rejectUnnamed: false))
            XCTAssertTrue(sites.blocks(input, rejectUnnamed: true))
        }
        XCTAssertEqual(sites.unnamed, 10)
        XCTAssertEqual(sites.blocked, 0)
        sites.apply(.remove(host: "example.test"))
        XCTAssertEqual(sites.unnamed, 0)
    }

    func testRejectsUnscopedRulesAndBadInputEvenAcrossCodingBoundary() throws {
        var sites = SiteFirewall()
        for input in ["", ".", "..", "*.test", "com", ".example.test", "a..test", "api.test..", "a_b.test", "a test.dev",
                      "a.-test", "end-.test", "a.test/other", "a.test:80", "https://a.test", "1.2.3.4", "[::1]", "a.test\n",
                      "é.test", "a.test\0", String(repeating: "a", count: 64) + ".test", String(repeating: "ab.", count: 85)] {
            let change = SiteFirewall.Change.block(host: input, subdomains: true)
            let data = try JSONEncoder().encode(change)
            XCTAssertFalse(sites.apply(try JSONDecoder().decode(SiteFirewall.Change.self, from: data)), input)
        }
        XCTAssertEqual(SiteFirewall.hostname("XN--EXAMPLE-TEST.dev"), "xn--example-test.dev")
        for index in 0..<64 { XCTAssertTrue(sites.apply(.block(host: "s\(index).test", subdomains: true))) }
        XCTAssertFalse(sites.apply(.block(host: "extra.test", subdomains: false)))
        XCTAssertEqual(try JSONDecoder().decode(SiteFirewall.self, from: JSONEncoder().encode(sites)), sites)
    }

    #if os(macOS)
    private final class Peer: SiteFilterController {
        let uid: uid_t
        var closed = false
        init(_ uid: uid_t) { self.uid = uid }
    }

    func testAccountRulesUseOnlyTheOwnersFlowsAndSuppliedNames() {
        var filter = AccountSiteFirewall()
        let user = Peer(502)
        XCTAssertEqual(filter.update(.block(host: "example.test", subdomains: true), from: user), true)
        XCTAssertFalse(filter.blocks(uid: 501, hostname: "example.test", endpointName: nil))
        XCTAssertFalse(filter.blocks(uid: 501, hostname: nil, endpointName: nil))
        XCTAssertTrue(filter.blocks(uid: 502, hostname: "a.example.test", endpointName: "192.0.2.1"))
        XCTAssertTrue(filter.blocks(uid: 502, hostname: nil, endpointName: "example.test"))
        XCTAssertTrue(filter.blocks(uid: 502, hostname: "", endpointName: "a.example.test"))
        XCTAssertFalse(filter.blocks(uid: 502, hostname: "other.test", endpointName: "example.test"))
        XCTAssertFalse(filter.blocks(uid: 502, hostname: nil, endpointName: "192.0.2.1"))
        XCTAssertEqual(filter.sites.unnamed, 1)
        XCTAssertEqual(filter.sites.blocked, 3)
    }

    func testSiteControllerCannotReadOrReleaseSomeoneElsesRules() {
        var filter = AccountSiteFirewall()
        let a = Peer(501), b = Peer(502), otherWindow = Peer(501)
        let add = SiteFirewall.Change.block(host: "example.test", subdomains: false)
        XCTAssertNil(filter.update(add, from: Peer(0)))
        XCTAssertEqual(filter.update(nil, from: b), true)
        XCTAssertEqual(filter.update(add, from: a), true)
        XCTAssertNil(filter.update(nil, from: b))
        XCTAssertNil(filter.update(.remove(host: "example.test"), from: otherWindow))
        filter.detach(otherWindow)
        XCTAssertTrue(filter.sites.active)
        filter.detach(a)
        XCTAssertFalse(filter.sites.active)
        XCTAssertNil(filter.update(add, from: a))
        XCTAssertEqual(filter.update(add, from: b), true)
        XCTAssertEqual(filter.update(.remove(host: "example.test"), from: b), true)
        XCTAssertNil(filter.owner)
    }
    #endif

    #if canImport(Network)
    func testFragmentedConnectWaitsForGatewaySuccess() {
        var gate = RouteHandshake(.http)
        let first = Data("CONNECT Docs.Example.Test:443 HTTP/1.1\r\nHo".utf8)
        let last = Data("st: docs.example.test:443\r\n\r\n".utf8)
        XCTAssertEqual(gate.receive(first, fromClient: true), .more)
        XCTAssertEqual(gate.receive(last, fromClient: true), .send(first + last, host: "docs.example.test"))
        let response = Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8) + Data([0, 1, 2])
        XCTAssertEqual(gate.receive(response.prefix(14), fromClient: false), .more)
        XCTAssertEqual(gate.receive(response.dropFirst(14), fromClient: false), .established(response))
    }

    func testUnsupportedRequestsAndRetriesNeverStartAnOpaqueRelay() {
        let good = "CONNECT docs.example.test:443 HTTP/1.1\r\nHost: docs.example.test:443\r\n\r\n"
        for text in ["GET http://example.test/ HTTP/1.1\r\n\r\n", "CONNECT 127.0.0.1:443 HTTP/1.1\r\n\r\n",
                     "CONNECT example.test:443 HTTP/1.1\r\nHost: wrong.test\r\n\r\n", good + good,
                     "CONNECT a.test:443 HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", String(repeating: "a", count: 16_384)] {
            var gate = RouteHandshake(.http)
            XCTAssertEqual(gate.receive(Data(text.utf8), fromClient: true), .unsupported)
        }
        var gate = RouteHandshake(.http)
        _ = gate.receive(Data(good.utf8), fromClient: true)
        var pipelined = gate
        XCTAssertEqual(pipelined.receive(Data(good.utf8), fromClient: true), .unsupported)
        XCTAssertEqual(gate.receive(Data("HTTP/1.1 407 Proxy Authentication Required\r\n\r\n".utf8), fromClient: false), .gatewayFailed)
    }

    func testSocksForwardsCompleteMethodOfferAndRequiresNoAuthSelection() {
        let offer = Data([5, 2, 0, 1])
        var gate = RouteHandshake(.socks5)
        XCTAssertEqual(gate.receive(offer.prefix(3), fromClient: true), .more)
        XCTAssertEqual(gate.receive(offer.suffix(1), fromClient: true), .send(offer, host: nil))
        XCTAssertEqual(gate.receive(Data([5, 1]), fromClient: false), .gatewayFailed)
        for invalid in [Data([5, 0]), Data([5, 1, 2]), offer + Data([5])] {
            var other = RouteHandshake(.socks5)
            XCTAssertEqual(other.receive(invalid, fromClient: true), .unsupported)
        }
    }

    func testSocksRequiresNamedConnectAndValidatedGatewayReplies() {
        var gate = RouteHandshake(.socks5)
        let greeting = Data([5,1,0]), method = Data([5,0])
        XCTAssertEqual(gate.receive(greeting, fromClient: true), .send(greeting, host: nil))
        XCTAssertEqual(gate.receive(method, fromClient: false), .send(method, host: nil))
        var invalid = gate
        XCTAssertEqual(invalid.receive(Data([5,1,0,1,127,0,0,1,0,80]), fromClient: true), .unsupported)
        let request = Data([5,1,0,3,6]) + Data("a.test".utf8) + Data([1,187])
        XCTAssertEqual(gate.receive(request.prefix(6), fromClient: true), .more)
        XCTAssertEqual(gate.receive(request.dropFirst(6), fromClient: true), .send(request, host: "a.test"))
        let response = Data([5,0,0,1,127,0,0,1,0,80])
        XCTAssertEqual(gate.receive(response.prefix(3), fromClient: false), .more)
        XCTAssertEqual(gate.receive(response.dropFirst(3), fromClient: false), .established(response))
    }
    #endif
}
