#if os(macOS)
import XCTest
@testable import PortManagerLib

final class SitePolicyTests: XCTestCase {
    let allow = SitePolicy(mode: .allow, rules: [.init(host: "api.example.test", subdomains: true)])
    let block = SitePolicy(mode: .block, rules: [.init(host: "example.test", subdomains: true)])

    func testAllowOnlyModeIsExplicitAndBounded() throws {
        var sites = SiteFirewall()
        XCTAssertTrue(sites.apply(.allow(host: "Api.Example.test.", subdomains: true)))
        XCTAssertEqual(sites.policy, allow)
        XCTAssertFalse(sites.apply(.block(host: "other.test", subdomains: false)))
        XCTAssertFalse(sites.blocks("api.example.test", rejectUnnamed: true))
        XCTAssertFalse(sites.blocks("v2.api.example.test", rejectUnnamed: true))
        XCTAssertTrue(sites.blocks("notapi.example.test", rejectUnnamed: true))
        XCTAssertTrue(sites.blocks("api.example.test.invalid", rejectUnnamed: true))
        XCTAssertFalse(sites.blocks(nil, rejectUnnamed: false))
        XCTAssertTrue(sites.blocks(nil, rejectUnnamed: true))
        XCTAssertEqual(sites.hits["api.example.test"], 2)
        XCTAssertEqual(sites.blocked, 2)
        XCTAssertEqual(sites.unnamed, 2)
        XCTAssertTrue(sites.apply(.remove(host: "api.example.test")))
        XCTAssertFalse(sites.active)
        XCTAssertFalse(sites.blocks("other.test", rejectUnnamed: true))
    }

    func testInvalidReplacementCannotClearAnActivePolicy() throws {
        var sites = SiteFirewall()
        XCTAssertTrue(sites.apply(.replace(allow)))
        let repeated = allow.rules + allow.rules
        let many = (0...SiteFirewall.limit).map { SitePolicy.Rule(host: "v\($0).test", subdomains: false) }
        for entries in [[], repeated, many, [.init(host: "Example.test", subdomains: false)],
                        [.init(host: "https://example.test", subdomains: false)]] {
            let change = SiteFirewall.Change.replace(SitePolicy(mode: .block, rules: entries))
            let data = try JSONEncoder().encode(change)
            XCTAssertFalse(sites.apply(try JSONDecoder().decode(SiteFirewall.Change.self, from: data)))
            XCTAssertEqual(sites.policy, allow)
        }
    }

    func testPermitIsExactExpiresWithoutAPollAndCannotBeRenewedSilently() {
        for policy in [allow, block] {
            var sites = SiteFirewall()
            sites.apply(.replace(policy))
            let add = SiteFirewall.Change.permit(host: "FILES.example.test.", minutes: 5)
            XCTAssertFalse(sites.apply(.permit(host: "files.example.test", minutes: 999)))
            XCTAssertTrue(sites.apply(add, now: 50))
            XCTAssertFalse(sites.apply(add, now: 51))
            XCTAssertFalse(sites.blocks("files.example.test", rejectUnnamed: true, now: 349.9))
            XCTAssertTrue(sites.blocks("v2.files.example.test", rejectUnnamed: true, now: 60))
            XCTAssertTrue(sites.blocks("files.example.test", rejectUnnamed: true, now: 350))
            XCTAssertTrue(sites.permits.isEmpty)
            XCTAssertTrue(sites.apply(add, now: 351))
            XCTAssertTrue(sites.apply(.revoke(host: "files.example.test"), now: 352))
            XCTAssertTrue(sites.blocks("files.example.test", rejectUnnamed: true, now: 353))
            XCTAssertTrue(sites.apply(add, now: 354))
            XCTAssertTrue(sites.apply(.replace(policy)))
            XCTAssertTrue(sites.permits.isEmpty)
        }
    }

    func testPermitsNeverReappearWhenRulesAreRemovedAndRecreated() {
        var sites = SiteFirewall()
        sites.apply(.replace(block))
        sites.apply(.block(host: "else.test", subdomains: false))
        for i in 0..<SiteFirewall.permitLimit {
            XCTAssertTrue(sites.apply(.permit(host: "s\(i).example.test", minutes: 15)))
        }
        XCTAssertFalse(sites.apply(.permit(host: "extra.example.test", minutes: 15)))
        sites.apply(.remove(host: "example.test"))
        sites.apply(.block(host: "example.test", subdomains: true))
        XCTAssertTrue(sites.permits.isEmpty)
        sites.apply(.replace(allow))
        XCTAssertTrue(sites.apply(.permit(host: "x.test", minutes: 15)))
        XCTAssertTrue(sites.apply(.allow(host: "x.test", subdomains: false)))
        XCTAssertTrue(sites.apply(.remove(host: "x.test")))
        XCTAssertTrue(sites.blocks("x.test", rejectUnnamed: true))
    }

    func testDecisionHistoryRetainsOnlyReviewedNamesAndClearsOnStop() throws {
        var sites = SiteFirewall()
        sites.apply(.replace(block))
        XCTAssertTrue(sites.blocks("internal.example.test", rejectUnnamed: true))
        XCTAssertTrue(sites.history.isEmpty)
        sites.apply(.recordDecisions(true))
        for _ in 0...SiteFirewall.historyLimit {
            XCTAssertTrue(sites.blocks("internal.example.test", rejectUnnamed: true))
        }
        XCTAssertFalse(sites.blocks("hidden.other.test", rejectUnnamed: true))
        XCTAssertFalse(sites.blocks(nil, rejectUnnamed: false))
        XCTAssertTrue(sites.apply(.permit(host: "temp.example.test", minutes: 15)))
        XCTAssertFalse(sites.blocks("temp.example.test", rejectUnnamed: true))
        XCTAssertEqual(sites.history.count, SiteFirewall.historyLimit)
        XCTAssertEqual(sites.history.suffix(4).map(\.outcome), [.blocked, .allowed, .skipped, .exception])
        XCTAssertEqual(sites.history.first?.rule, "example.test")
        let bytes = try JSONEncoder().encode(sites)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("internal.example"))
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("hidden.other"))
        sites.apply(.recordDecisions(false))
        XCTAssertTrue(sites.history.isEmpty)
        XCTAssertTrue(sites.apply(.clear))
        XCTAssertEqual(sites, SiteFirewall())
    }

    private final class Peer: SiteFilterController {
        let uid: uid_t = 501
        var closed = false
    }

    func testAccountBlockWinsAndProcessRuleCannotFollowAReusedPID() {
        var gate = AccountSiteFirewall()
        let peer = Peer(), other = Peer()
        let a = FilterSubject(pid: 8, token: "A")
        let b = FilterSubject(pid: 8, token: "B")
        var live = a
        func matches(_ s: FilterSubject, _ uid: uid_t) -> Bool { s == live && uid == 501 }
        func request(_ host: String, _ pid: Int, _ uid: uid_t = 501) -> Bool {
            gate.blocks(uid: uid, hostname: host, endpointName: nil, pid: pid, matches: matches)
        }
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: a, matches: matches), true)
        XCTAssertNil(gate.update(.clear, from: other, subject: a, matches: matches))
        XCTAssertTrue(request("other.test", 8))
        XCTAssertFalse(request("other.test", 9))
        XCTAssertFalse(request("other.test", 8, 504))
        XCTAssertFalse(request("api.example.test", 8))
        XCTAssertEqual(gate.update(.replace(block), from: peer), true)
        XCTAssertTrue(request("api.example.test", 8))
        XCTAssertTrue(request("api.example.test", 9))
        XCTAssertEqual(gate.update(.permit(host: "api.example.test", minutes: 5), from: peer), true)
        XCTAssertFalse(request("api.example.test", 8))
        live = b
        XCTAssertFalse(request("other.test", 8))
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: a, matches: matches), false)
        XCTAssertTrue(gate.processes.isEmpty)
        XCTAssertTrue(gate.sites.active)
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: b, matches: matches), true)
        XCTAssertEqual(gate.update(.clear, from: peer), true)
        XCTAssertTrue(request("other.test", 8))
        gate.expire { _, _ in false }
        XCTAssertNil(gate.owner)
        XCTAssertFalse(request("other.test", 8))
    }

    func testOpenProcessEditorCannotFallBackToAccountAfterProcessExit() {
        var gate = AccountSiteFirewall()
        let peer = Peer(), old = FilterSubject(pid: 8, token: "old")
        XCTAssertEqual(gate.update(.replace(block), from: peer), true)
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: old) { _, _ in true }, true)
        XCTAssertEqual(gate.update(nil, from: peer, subject: old) { _, _ in false }, false)
        XCTAssertTrue(gate.processes.isEmpty)
        XCTAssertEqual(gate.update(.clear, from: peer, subject: old) { _, _ in false }, false)
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: old) { _, _ in false }, false)
        XCTAssertEqual(gate.sites.policy, block)
        XCTAssertTrue(gate.blocks(uid: peer.uid, hostname: "example.test", endpointName: nil, pid: old.pid))
    }

    func testSeparateProcessRulesExpireIndependentlyAndAreBounded() {
        var gate = AccountSiteFirewall()
        let peer = Peer()
        for pid in 2..<(AccountSiteFirewall.processLimit + 2) {
            let item = FilterSubject(pid: pid, token: "owner")
            XCTAssertEqual(gate.update(.replace(block), from: peer, subject: item) { _, _ in true }, true)
        }
        XCTAssertEqual(gate.update(.replace(block), from: peer, subject: .init(pid: 70, token: "owner")) { _, _ in true }, false)
        let reused = FilterSubject(pid: 2, token: "new")
        XCTAssertEqual(gate.update(.replace(allow), from: peer, subject: reused) { _, _ in true }, true)
        gate.expire { s, _ in s == reused }
        XCTAssertEqual(Array(gate.processes.keys), [reused])
        gate.detach(peer)
        XCTAssertTrue(gate.processes.isEmpty)
        XCTAssertNil(gate.owner)
    }

    private func tempDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testOfflineEditorNormalizesBulkInputAndRejectsAmbiguousNames() throws {
        let value = try SitePolicy.parse(mode: .allow, exact: " one.example.test. \r\n\r\nTwo.test\n",
                                         includingChildren: "assets.test\n")
        XCTAssertEqual(value.rules.map(\.host), ["one.example.test", "two.test", "assets.test"])
        XCTAssertEqual(value.rules.map(\.subdomains), [false, false, true])
        XCTAssertThrowsError(try SitePolicy.parse(mode: .allow, exact: "", includingChildren: " \n"))
        for invalid in ["ONE.test.", "https://two.test", "*.test", "192.0.2.1", "two.test:443", "three.test/path"] {
            XCTAssertThrowsError(try SitePolicy.parse(mode: .block, exact: "one.test", includingChildren: invalid))
        }
        let names = (0...SiteFirewall.limit).map { "host\($0).test" }.joined(separator: "\n")
        XCTAssertThrowsError(try SitePolicy.parse(mode: .allow, exact: names, includingChildren: ""))
        XCTAssertThrowsError(try SitePolicy.parse(mode: .allow, exact: String(repeating: " ", count: 32_769),
                                                  includingChildren: "one.test"))
    }

    func testEditingNeverChangesTheLiveCopyAndStaleEditorsCannotOverwrite() throws {
        let archive = SitePolicyArchive(directory: try tempDirectory())
        let old = try archive.save(block, name: "First")
        XCTAssertEqual(try archive.load().first, old)
        var live = SiteFirewall()
        live.apply(.replace(old.policy))
        for i in 1..<SitePolicyArchive.limit { try archive.save(block, name: "Name \(i)") }
        XCTAssertThrowsError(try archive.save(block, name: "Full"))
        XCTAssertThrowsError(try archive.save(allow, name: "Name 1", replacing: old))
        let saved = try archive.save(allow, name: "Edited", replacing: old)
        XCTAssertThrowsError(try archive.save(block, name: "Stale", replacing: old))
        XCTAssertThrowsError(try archive.delete(old))
        let latest = try XCTUnwrap(archive.load().first)
        XCTAssertEqual(latest, saved)
        XCTAssertEqual(latest.id, old.id)
        XCTAssertEqual(latest.policy, allow)
        XCTAssertTrue(live.blocks("api.example.test", rejectUnnamed: true))
        XCTAssertTrue(live.apply(.replace(latest.policy)))
        XCTAssertFalse(live.blocks("api.example.test", rejectUnnamed: true))
    }

    func testPrivateProfileRoundTripAndStaleDelete() throws {
        let dir = try tempDirectory()
        let first = SitePolicyArchive(directory: dir), second = SitePolicyArchive(directory: dir)
        var live = SiteFirewall()
        live.apply(.replace(block))
        live.apply(.permit(host: "temporary.example.test", minutes: 15))
        live.apply(.recordDecisions(true))
        _ = live.blocks("x.example.test", rejectUnnamed: true)
        try first.save(live.policy, name: " Build ")
        let original = try XCTUnwrap(second.load().first)
        XCTAssertEqual(original.name, "Build")
        XCTAssertEqual(original.policy, block)
        XCTAssertThrowsError(try first.save(allow, name: "BUILD"))
        XCTAssertThrowsError(try first.save(allow, name: "two\nlines"))
        XCTAssertThrowsError(try first.save(SitePolicy(), name: "empty"))
        let path = dir.appendingPathComponent("site-policies.json")
        let data = try String(contentsOf: path, encoding: .utf8)
        for key in ["temporary.example", "pid", "deadline", "history", "hits", "permits"] {
            XCTAssertFalse(data.contains(key))
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
        try first.delete(original)
        try second.save(allow, name: original.name)
        XCTAssertThrowsError(try first.delete(original))
        XCTAssertEqual(try first.load().first?.policy, allow)
        XCTAssertEqual(live.permits.count, 1)
    }

    func testArchiveRejectsInvalidFilesAndNeverOverwritesThem() throws {
        let dir = try tempDirectory()
        let archive = SitePolicyArchive(directory: dir)
        let file = dir.appendingPathComponent("site-policies.json")
        try archive.save(block, name: "A")
        let original = try String(contentsOf: file, encoding: .utf8)
        for text in [original.replacingOccurrences(of: "example.test", with: "*.test"),
                     original.replacingOccurrences(of: "\"version\":1", with: "\"version\":100"),
                     "{", String(repeating: "a", count: 512 * 1_024 + 1)] {
            try Data(text.utf8).write(to: file)
            XCTAssertThrowsError(try archive.save(allow, name: "B"))
            XCTAssertEqual(try Data(contentsOf: file), Data(text.utf8))
        }
        try Data(original.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertThrowsError(try archive.load())
        let old = dir.appendingPathComponent("original")
        try FileManager.default.moveItem(at: file, to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: old.path)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: old)
        XCTAssertThrowsError(try archive.save(allow, name: "B"))
        XCTAssertEqual(try Data(contentsOf: old), Data(original.utf8))
    }
}
#endif
