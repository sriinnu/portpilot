#if os(macOS)
import XCTest
@testable import PortManagerLib

final class ProcessNetworkPolicyTests: XCTestCase {
    let a = FilterSubject(pid: 61, token: "A")
    let b = FilterSubject(pid: 62, token: "B")
    var gate = ProcessNetworkPolicy<Int>()
    var released: [Int: ProcessRule] = [:]
    var identities: [FilterSubject] = []

    override func setUp() {
        identities = [a, b]
    }

    private func matches(_ subject: FilterSubject) -> Bool { identities.contains(subject) }
    private func release(_ id: Int, _ rule: ProcessRule) {
        XCTAssertNil(released.updateValue(rule, forKey: id), "flow resumed twice")
    }

    @discardableResult
    private func apply(_ rule: ProcessRule, to subject: FilterSubject, now: TimeInterval = 10) -> Bool {
        gate.apply(FilterCommand(subject: subject, rule: rule), now: now, matches: matches, release: release)
    }

    func testPauseBlockAndReleaseOnlySelectedProcess() {
        XCTAssertTrue(apply(.pause, to: a))
        XCTAssertEqual(gate.decide(1, pid: a.pid, now: 11, matches: matches), .pause)
        XCTAssertEqual(gate.decide(2, pid: b.pid, now: 11, matches: matches), .allow)
        XCTAssertTrue(apply(.block, to: a, now: 12))
        XCTAssertEqual(released, [1: .block])
        XCTAssertEqual(gate.decide(3, pid: a.pid, now: 13, matches: matches), .block)
        XCTAssertEqual(gate.receipts(now: 14).first?.dropped, 2)
        XCTAssertTrue(apply(.allow, to: a, now: 15))
        XCTAssertEqual(gate.decide(4, pid: a.pid, now: 16, matches: matches), .allow)
        XCTAssertFalse(apply(.allow, to: a))
    }

    func testIncarnationChangeAndMissingIdentityCannotAuthorizeNewFlows() {
        let changed = FilterSubject(pid: a.pid, token: "new")
        XCTAssertFalse(apply(.block, to: changed))
        XCTAssertTrue(apply(.pause, to: a))
        XCTAssertEqual(gate.decide(5, pid: a.pid, now: 12, matches: matches), .pause)
        identities = [changed]
        XCTAssertEqual(gate.decide(6, pid: a.pid, now: 13, matches: matches), .allow)
        XCTAssertFalse(apply(.block, to: a))
        gate.expire(now: 14, matches: matches, release: release)
        XCTAssertEqual(released[5], .allow)
        XCTAssertTrue(gate.receipts(now: 14).isEmpty)
    }

    func testPauseCapTimeoutAndControllerDisconnect() {
        XCTAssertTrue(apply(.pause, to: a))
        XCTAssertTrue(apply(.pause, to: b, now: 11))
        for id in 0..<64 { XCTAssertEqual(gate.decide(id, pid: a.pid, now: 12, matches: matches), .pause) }
        XCTAssertEqual(gate.decide(64, pid: b.pid, now: 12, matches: matches), .allow)
        XCTAssertEqual(gate.receipts(now: 12).last?.overflowAllowed, 1)
        XCTAssertTrue(apply(.pause, to: a, now: 39))
        XCTAssertEqual(gate.decide(65, pid: a.pid, now: 40, matches: matches), .allow)
        gate.expire(now: 40, matches: matches, release: release)
        XCTAssertEqual(released.count, 64)
        XCTAssertEqual(gate.decide(66, pid: b.pid, now: 40, matches: matches), .pause)
        gate.reset(release: release)
        gate.reset(release: release)
        XCTAssertEqual(released[66], .allow)
        XCTAssertTrue(gate.receipts(now: 41).isEmpty)
    }

    func testNetworkScopeNeverBroadensWhenTheEndpointIsMissingOrInvalid() {
        let scope = DestinationScope(network: "192.0.2.0/24", port: 443)
        XCTAssertFalse(DestinationScope(network: "0.0.0.0/0").valid)
        XCTAssertFalse(DestinationScope(port: 65536).valid)
        XCTAssertFalse(DestinationScope(network: "not-an-address").valid)
        let command = FilterCommand(subject: a, rule: .block, scope: scope)
        XCTAssertTrue(gate.apply(command, now: 1, matches: matches, release: release))
        func check(_ ip: String?, _ port: Int?, now: TimeInterval = 2) -> ProcessRule {
            gate.decide(1, pid: a.pid, address: ip, remotePort: port, now: now, matches: matches)
        }
        XCTAssertEqual(check("192.0.2.101", 443), .block)
        XCTAssertEqual(check("192.0.2.101", 80), .allow)
        XCTAssertEqual(check("192.0.3.101", 443), .allow)
        XCTAssertEqual(check(nil, 443), .allow)
        XCTAssertEqual(check("192.0.2.101", nil), .allow)
        XCTAssertFalse(apply(.block, to: a))
        XCTAssertEqual(check("192.0.2.101", 443, now: 301), .allow)
        XCTAssertTrue(DestinationScope(network: "2001:db8::/32").includes(address: "2001:db8::12", remotePort: nil))
    }

    func testOwnerAndStartTokenMatchOnlyOwnIncarnation() throws {
        let pid = Int(getpid())
        let token = try XCTUnwrap(PortManager().processIncarnationToken(pid: pid))
        let subject = FilterSubject(pid: pid, token: token)
        XCTAssertTrue(subject.matches(uid: getuid()))
        XCTAssertFalse(subject.matches(uid: 0))
        XCTAssertFalse(FilterSubject(pid: pid, token: token + "0").matches(uid: getuid()))
        XCTAssertFalse(FilterSubject(pid: 1, token: token).matches(uid: getuid()))
    }
}
#endif
