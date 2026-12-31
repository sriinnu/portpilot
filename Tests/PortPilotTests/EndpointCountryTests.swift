#if canImport(Darwin) || canImport(Glibc)
import XCTest
@testable import PortManagerLib

final class EndpointCountryTests: XCTestCase {
    func testRealBundledCountryTableAndCorruptHeader() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = "Sources/PortPilot/Assets.xcassets/CountryRanges.dataset/countries.bin"
        let bytes = try Data(contentsOf: project.appendingPathComponent(path))
        let table = try EndpointCountries(bundled: bytes)
        XCTAssertEqual(bytes.count, 8_401_158)
        XCTAssertThrowsError(try EndpointCountries(bundled: bytes.prefix(11)))
        XCTAssertThrowsError(try EndpointCountries(bundled: bytes.dropLast()))
        for (host, code) in [("1.0.0.0", "AU"), ("1.0.0.255", "AU"), ("1.0.1.0", "CN"),
                             ("[::ffff:1.0.1.0]", "CN"), ("[2606:4700:f:ffff:ffff:ffff:ffff:ffff]", "CA"),
                             ("[2606:4700:10::]", "US"), ("[2404:6800:4000::1]", "IN")] {
            XCTAssertEqual(EndpointCountries.region(of: "\(host):443", using: table), .country(code), host)
        }
        XCTAssertEqual(EndpointCountries.region(of: "127.0.0.1:8080", using: table), .local)
    }

    private let fixture = """
        1.1.1.1,1.1.1.4,AU
        2.2.2.2,2.2.2.2,DE
        8.8.8.8,8.8.8.8,ZZ
        2400::1,2400::ffff,IN
        """

    func testRangeBoundsAndMappedIPv6() throws {
        let index = try EndpointCountries(csv: Data(fixture.utf8))
        for host in ["1.1.1.1", "1.1.1.4", "[::ffff:1.1.1.2]"] {
            XCTAssertEqual(EndpointCountries.region(of: "\(host):443", using: index), .country("AU"))
        }
        XCTAssertEqual(EndpointCountries.region(of: "[2400::ffff]:80", using: index), .country("IN"))
        for host in ["1.1.1.0", "1.1.1.5", "[2400::]", "example.test", "8.8.8.8"] {
            XCTAssertEqual(EndpointCountries.region(of: "\(host):443", using: index), .unknown)
        }
        XCTAssertEqual(EndpointCountries.region(of: "2.2.2.2:53", using: nil), .unknown)
    }

    func testNoLocationForLocalAndSpecialAddresses() throws {
        let all = "0.0.0.0,255.255.255.255,US\n::,ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,US"
        let index = try EndpointCountries(csv: Data(all.utf8))
        for host in ["127.0.0.1", "10.1.1.1", "100.64.0.1", "172.20.2.3", "192.168.3.4", "169.254.1.2",
                     "192.0.2.1", "198.18.1.1", "203.0.113.1", "[::1]", "[fe80::a%en0]", "[fc00::1]",
                     "[::ffff:127.0.0.1]", "[2001:db8::1]", "255.255.255.255"] {
            XCTAssertEqual(EndpointCountries.region(of: "\(host):443", using: index), .local, host)
        }
    }

    func testMalformedAndOverlappingDataRejected() {
        for input in ["", "1.1.1.1,1.1.1.2,ZZZ", "2.2.2.2,1.1.1.1,DE", "::1,1.1.1.1,GB",
                      "a,b,DE", "1.1.1.1,1.1.1.2,US\n1.1.1.2,1.1.1.3,IN", "1.1.1.1\0x,1.1.1.2,DE"] {
            XCTAssertThrowsError(try EndpointCountries(csv: Data(input.utf8)))
        }
    }

    func testListenersAndClosingSocketsAreNotOutboundPins() throws {
        let rows = [("1.1.1.1", 55000), ("2.2.2.2", 8080), ("1.1.1.1", 55001)].map { host, port in
            EstablishedConnection(localAddress: "127.0.0.1:\(port)", remoteAddress: "\(host):443",
                                  state: port == 55001 ? "CLOSE_WAIT" : "ESTABLISHED",
                                  pid: 44, processName: "Example", user: "fixture")
        }
        let ports = [PortProcess(port: 8080, protocolName: "TCP", pid: 44, user: "fixture", command: "Example")]
        let groups = EndpointCountries.groups(rows, ports: ports, using: try EndpointCountries(csv: Data(fixture.utf8)))
        XCTAssertEqual(groups.map(\.id), [.country("AU"), .listener])
        XCTAssertEqual(groups.map(\.rows.count), [1, 1])
        XCTAssertEqual(groups.first?.rows.first?.remoteAddress, "1.1.1.1:443")
    }
}
#endif
