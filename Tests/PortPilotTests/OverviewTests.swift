import XCTest
@testable import PortManagerLib

final class OverviewTests: XCTestCase {
    func testCredentialTrickNeverStoresPathOrCredentials() throws {
        let result = try LinkInspection.check("https://example.org@elsewhere.test:8080/private?q=private#private",
                                              expecting: "example.org")
        XCTAssertEqual(result.host, "elsewhere.test")
        XCTAssertEqual(result.port, 8080)
        XCTAssertEqual(result.matchesExpected, false)
        XCTAssertEqual(result.warnings.count, 3)
        XCTAssertFalse(String(describing: result).contains("private"))
    }

    func testDomainComparisonUsesWholeLabels() throws {
        for host in ["example.org.other.test", "nexample.org", "example.org.test"] {
            XCTAssertEqual(try LinkInspection.check("https://\(host)", expecting: "example.org").matchesExpected, false)
        }
        let result = try LinkInspection.check("https://accounts.Example.org./", expecting: "Example.org")
        XCTAssertEqual(result.matchesExpected, true)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertEqual(result.port, 443)
        XCTAssertNil(try LinkInspection.check("https://example.org").matchesExpected)
        XCTAssertThrowsError(try LinkInspection.check("https://example.org", expecting: "https://example.org"))
    }

    func testNonWebAmbiguousAndMalformedAddressesRefused() {
        for input in ["", "file:///tmp/test", "javascript:void(0)", "//test", "https:///home",
                      "https://example.org\\@test", "https://a@b@c", "https://ex%61mple.org/",
                      "https://example.org:99999", "https://example.org:", "https://example.org:0",
                      "https://example.org:abc", "https://a..b", "https://example.org/\n",
                      "https://e\u{202E}test.org", "http://127.1", "http://2130706433", "http://0x7f000001",
                      "https://example.org/" + String(repeating: "x", count: 8192)] {
            XCTAssertThrowsError(try LinkInspection.check(input))
        }
    }

    func testIPUnicodeAndEmbeddedURLWarnings() throws {
        XCTAssertEqual(try LinkInspection.check("http://[::1]:8000").warnings.count, 3)
        XCTAssertEqual(try LinkInspection.check("http://127.0.0.1").warnings.count, 2)
        let result = try LinkInspection.check("https://bücher.example/?url=https%3A%2F%2Fother.example")
        XCTAssertEqual(result.host, "xn--bcher-kva.example")
        XCTAssertEqual(result.warnings.count, 2)
        XCTAssertEqual(try LinkInspection.check("https://xn--bcher-kva.example").warnings.count, 1)
    }

    func testExplicitPorts() {
        XCTAssertEqual(ConnectionSearch.port("[fe80::2%en0]:8080"), 8080)
        XCTAssertEqual(ConnectionSearch.port("127.0.0.1:8001"), 8001)
        for endpoint in ["::1", "2001:db8::80", "*:*", "[::1]:0", "test:65536", "test:https"] {
            XCTAssertNil(ConnectionSearch.port(endpoint))
        }
    }

    private func sample(_ rows: String) -> TrafficSample? {
        TrafficSample(csv: ",bytes_in,bytes_out,\n" + rows)
    }

    func testCounterDeltasSkipChurnAndResets() throws {
        let first = try XCTUnwrap(sample("App,1.10,25,100,\nB.20,100,100,\nC.30,1,1,\n"))
        let second = try XCTUnwrap(sample("App,1.10,35,102,\nB.20,5,120,\nD.30,300,300,\n"))
        XCTAssertEqual(second.change(since: first), .init(received: 10, sent: 2))
        XCTAssertNil(sample("App,1.10,1,0,\n")?.change(since: first))
        XCTAssertNil(sample("New.40,500,500,\n")?.change(since: first))
        XCTAssertEqual(first.change(since: first), .init())
    }

    func testPartialCounterRowsNeverProduceAZeroSample() {
        XCTAssertNil(TrafficSample(csv: "name,bytes_sent,bytes_received,\nA.1,1,2,\n"))
        for bad in ["", "bad,1,2,", "A.1,1,2,\nB.2,3", "A.1,1,2,\nA.1,1,2,", "B.3,1,NaN,"] {
            XCTAssertNil(sample(bad))
        }
    }
}
