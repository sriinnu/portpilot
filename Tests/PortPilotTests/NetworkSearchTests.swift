import XCTest
@testable import PortManagerLib

final class NetworkSearchTests: XCTestCase {
    private let connections = [
        EstablishedConnection(id: "web", localAddress: "127.0.0.1:58443", remoteAddress: "[::1]:443",
                              state: "ESTABLISHED", pid: 1443, processName: "Browser", user: "fixture", isBlocklisted: true),
        EstablishedConnection(id: "worker", localAddress: "[::1]:443", remoteAddress: "127.0.0.1:8443",
                              state: "ESTABLISHED", pid: 443, processName: "Worker", user: "fixture"),
        EstablishedConnection(id: "unknown", localAddress: "::443", remoteAddress: "[::443]",
                              state: "ESTABLISHED", pid: 9, processName: "Helper", user: "fixture")
    ]

    func testExactConnectionSearchSeparatesPortsPIDsAndIPv6Suffixes() {
        var search = ConnectionSearch(query: " 443 ")
        XCTAssertEqual(search.results(in: connections).count, 3)
        search.field = .remote
        XCTAssertEqual(search.results(in: connections).map(\.id), ["web"])
        search.field = .local
        XCTAssertEqual(search.results(in: connections).map(\.id), ["worker"])
        search.query = "58443"
        XCTAssertEqual(search.results(in: connections).map(\.id), ["web"])
        search.field = .pid
        search.query = "443"
        XCTAssertEqual(search.results(in: connections).map(\.id), ["worker"])
    }

    func testValidationAndAlertMatchesNeverBroadenAnInvalidQuery() {
        for value in ["-1", "0", "65536", "44 3", "+443", "443x", String(repeating: "9", count: 100)] {
            let search = ConnectionSearch(field: .remote, query: value)
            XCTAssertNotNil(search.validation)
            XCTAssertTrue(search.results(in: connections).isEmpty)
        }
        XCTAssertNil(ConnectionSearch(field: .remote, query: "65535").validation)
        XCTAssertNotNil(ConnectionSearch(field: .pid, query: "0").validation)
        XCTAssertNil(ConnectionSearch(field: .pid, query: "65536").validation)
        var search = ConnectionSearch(alertsOnly: true)
        XCTAssertEqual(search.results(in: connections).map(\.id), ["web"])
        search.query = "BROW"
        XCTAssertEqual(search.results(in: connections).map(\.id), ["web"])
        search.query = "worker"
        XCTAssertTrue(search.results(in: connections).isEmpty)
    }

    func testDecisionSearchUsesOnlyRetainedConfiguredNamesAndDoesNotMutateHistory() {
        var sites = SiteFirewall()
        XCTAssertTrue(sites.apply(.block(host: "example.test", subdomains: true)))
        XCTAssertTrue(sites.apply(.recordDecisions(true)))
        XCTAssertTrue(sites.blocks("private.example.test", rejectUnnamed: false))
        XCTAssertFalse(sites.blocks("unmatched.test", rejectUnnamed: false))
        XCTAssertFalse(sites.blocks(nil, rejectUnnamed: false))
        XCTAssertTrue(sites.blocks(nil, rejectUnnamed: true))
        XCTAssertTrue(sites.apply(.permit(host: "temp.example.test", minutes: 5)))
        XCTAssertFalse(sites.blocks("temp.example.test", rejectUnnamed: true))

        let original = sites
        var search = SiteDecisionSearch()
        XCTAssertEqual(search.results(in: sites.history).map(\.outcome), [.exception, .refused, .skipped, .allowed, .blocked])
        for outcome in SiteFirewall.Decision.Outcome.allCases {
            search.outcome = outcome
            XCTAssertEqual(search.results(in: sites.history).map(\.outcome), [outcome])
        }
        search = SiteDecisionSearch(query: " EXAMPLE.Test ")
        XCTAssertEqual(search.results(in: sites.history).map(\.outcome), [.exception, .blocked])
        search.outcome = .blocked
        XCTAssertEqual(search.results(in: sites.history).map(\.rule), ["example.test"])
        for term in ["private", "unmatched"] {
            XCTAssertTrue(SiteDecisionSearch(query: term).results(in: sites.history).isEmpty)
        }
        XCTAssertEqual(sites, original)
        XCTAssertTrue(sites.apply(.recordDecisions(false)))
        XCTAssertTrue(search.results(in: sites.history).isEmpty)
    }
}
