#if os(macOS)
import Darwin
import XCTest
@testable import PortManagerLib

final class ActivityRunTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)
    private let listener = ActivityLink(process: .init(pid: 88, name: "ExampleService"), kind: .tcpPort, endpoint: "57123")
    private let peer = ActivityLink(process: .init(pid: 88, name: "ExampleService"), kind: .tcpPeer, endpoint: "127.0.0.1:49157")

    private func temp() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: path) }
        return path
    }

    func testArchiveRejectsMultilinkLockBeforeChangingPermissions() throws {
        let directory = try temp()
        let original = directory.appendingPathComponent("fixture")
        let manager = FileManager.default
        XCTAssertTrue(manager.createFile(atPath: original.path, contents: Data()))
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
        try manager.linkItem(at: original, to: directory.appendingPathComponent(".activity-runs.lock"))
        let archive = ActivityArchive(directory: directory)
        XCTAssertThrowsError(try archive.save(finished([listener])))
        let attributes = try manager.attributesOfItem(atPath: original.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, NSNumber(value: 0o644))
        XCTAssertTrue(try archive.load().isEmpty)
    }

    private func finished(_ links: Set<ActivityLink>) -> ActivityRun {
        var run = ActivityRun(name: "Private project", started: origin)
        run.record(links, at: origin)
        run.stop(at: origin.addingTimeInterval(30))
        return run
    }

    func testFieldModeIncludesBothTransportsAndCollapsesRepeatedSockets() throws {
        let sockets = "p88\0cExampleService\0\n"
            + "f7\0PTCP\0n*:57123\0TST=LISTEN\0\n"
            + "f8\0PTCP\0n127.0.0.1:9999->127.0.0.1:49157\0TST=ESTABLISHED\0\n"
            + "f9\0PTCP\0n127.0.0.1:9876->127.0.0.1:49157\0TST=CLOSE_WAIT\0\n"
            + "f10\0PUDP\0n[::1]:57123\0\n"
            + "f11\0PUDP\0n*:*\0\n"
            + "p90\0cOther\0\nf11\0PUDP\0n[::1]:9998->[::1]:7777\0\n"
        XCTAssertEqual(try ActivitySampler.parse(sockets), [
            listener, peer, .init(process: listener.process, kind: .udpPort, endpoint: "57123"),
            .init(process: .init(pid: 90, name: "Other"), kind: .udpPeer, endpoint: "[::1]:7777")
        ])
        XCTAssertEqual(try ActivitySampler.parse(""), [])
    }

    func testOneOwnedLoopbackDescriptorIsACompleteResultForEitherProtocol() throws {
        for type in [SOCK_STREAM, SOCK_DGRAM] {
            let fd = socket(AF_INET, type, 0)
            guard fd >= 0 else { return XCTFail("No fixture socket") }
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(address.sin_len)
            let bound = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            guard bound else { return XCTFail("Could not bind fixture") }
            if type == SOCK_STREAM { XCTAssertEqual(listen(fd, 1), 0) }
            let filter = ["-a", "-p", String(getpid()), "-d", String(fd)]
            let output = try PortManager().runCommand("/usr/sbin/lsof", arguments: filter + ActivitySampler.arguments)
            let rows = try ActivitySampler.parse(output)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.kind, type == SOCK_STREAM ? .tcpPort : .udpPort)
            XCTAssertEqual(rows.first?.endpoint, String(UInt16(bigEndian: address.sin_port)))
        }
    }

    func testBadOrTruncatedRecordsDoNotProducePartialSnapshots() {
        let good = "p88\0cExampleService\0\nf7\0PTCP\0n*:57123\0TST=LISTEN\0\n"
        for suffix in ["p89\0cIncomplete\0\n", "f7\0PTCP\0n*:23", "warning\n", "f8\0PUDP\0nUNKNOWN\0\n",
                       "f8\0PTCP\0n*:42\0\n", "f9\0PTCP\0n*:123->secret.invalid:80\0\n",
                       "f8\0PUDP\0n*:80000\0\n", "f8\0PTCP\0n*:80->127.0.0.1:0\0\n"] {
            XCTAssertThrowsError(try ActivitySampler.parse(good + suffix))
        }
        XCTAssertThrowsError(try ActivitySampler.parse("f7\0PTCP\0n*:57123\0TST=LISTEN\0\n"))
        XCTAssertThrowsError(try PortManager().runCommand("/usr/bin/printf", arguments: ["\\377"]))
    }

    func testRewindHonorsFailureEmptyAndResumedObservations() {
        var run = ActivityRun(name: "one", started: origin)
        let samples: [Set<ActivityLink>?] = [nil, [listener], nil, [listener, peer], [peer], [], [listener]]
        for (index, snapshot) in samples.enumerated() {
            run.record(snapshot, at: origin.addingTimeInterval(TimeInterval(index * 15)))
        }
        for (index, snapshot) in samples.enumerated() {
            XCTAssertEqual(run.map(at: index).map(Set.init), snapshot)
        }
        XCTAssertNil(run.map(at: -1))
        XCTAssertNil(run.map(at: samples.count))
        XCTAssertEqual(run.successful, 5)
        XCTAssertEqual(run.coverageGaps, 2)
        XCTAssertTrue(run.samples[2].removed.isEmpty)
        XCTAssertEqual(run.samples[3].added.map { run.links[$0] }, [peer])
        XCTAssertEqual(run.links.count, 2)
        run.record([listener], at: origin.addingTimeInterval(240))
        XCTAssertEqual(run.coverageGaps, 3)
        run.stop()
        run.record([])
        XCTAssertEqual(run.samples.count, 8)
        XCTAssertTrue(run.validForArchive())
    }

    func testDifferenceIsWholeRunObservedLabelAndEndpointWithoutPIDChurn() throws {
        var current = ActivityRun(name: "test")
        current.record([listener, peer])
        current.record([])
        let otherPort = ActivityLink(process: .init(pid: 442, name: listener.process.name), kind: .tcpPort, endpoint: listener.endpoint)
        let otherPeer = ActivityLink(process: .init(pid: 88, name: "OtherService"), kind: peer.kind, endpoint: peer.endpoint)
        let old = finished([otherPort, otherPeer])
        let delta = try XCTUnwrap(current.difference(from: old))
        XCTAssertEqual(delta.here, [peer.relation])
        XCTAssertEqual(delta.there, [otherPeer.relation])
        var failed = ActivityRun(name: "failed")
        failed.record(nil)
        XCTAssertNil(current.difference(from: failed))
        XCTAssertEqual(current.difference(from: finished([]))?.here.count, 2)
    }

    func testRecordingStopsAtCapacityWithoutInventingAnEmptySample() {
        var run = ActivityRun(name: "capacity")
        run.record([peer])
        let oversized = Set((1...(ActivityRun.linkLimit + 1)).map { ActivityLink(process: .init(pid: $0, name: "service"), kind: .udpPort, endpoint: "8123") })
        run.record(oversized)
        XCTAssertEqual(run.end, .capacity)
        XCTAssertEqual(run.samples.count, 1)
        XCTAssertEqual(run.map(at: 0), [peer])
        var missed = ActivityRun(name: "missed")
        for _ in 0...ActivityRun.sampleLimit { missed.record(nil) }
        XCTAssertEqual(missed.samples.count, ActivityRun.sampleLimit)
        XCTAssertEqual(missed.end, .capacity)
        XCTAssertFalse(missed.validForArchive())
    }

    func testExplicitSavePrivateReadbackAndDeletion() throws {
        let parent = try temp()
        let dir = parent.appendingPathComponent("runs")
        let archive = ActivityArchive(directory: dir)
        XCTAssertTrue(try archive.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        var active = ActivityRun(name: "active")
        active.record([listener])
        XCTAssertThrowsError(try archive.save(active))
        let a = finished([listener, peer]), b = finished([])
        try archive.save(a)
        let other = ActivityArchive(directory: dir)
        try other.save(b)
        let loaded = try archive.load()
        XCTAssertEqual(loaded.map(\.id), [b.id, a.id])
        XCTAssertEqual(loaded[1].map(at: 0).map(Set.init), [listener, peer])
        let file = dir.appendingPathComponent("activity-runs.json")
        for (path, expected) in [(dir, 0o700), (file, 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, expected)
        }
        try archive.delete(a)
        XCTAssertEqual(try other.load().map(\.id), [b.id])
        XCTAssertThrowsError(try archive.delete(a))
    }

    func testCorruptionIsReportedAndNeverOverwritten() throws {
        let dir = try temp(), archive = ActivityArchive(directory: dir)
        let a = finished([listener])
        try archive.save(a)
        let file = dir.appendingPathComponent("activity-runs.json")
        let original = try String(contentsOf: file, encoding: .utf8)
        for replacement in ["-1", "99", "0,0"] {
            let corrupt = original.replacingOccurrences(of: "\"added\":[0]", with: "\"added\":[\(replacement)]")
            XCTAssertNotEqual(corrupt, original)
            try corrupt.write(to: file, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try archive.load())
            XCTAssertThrowsError(try archive.save(finished([peer])))
            XCTAssertThrowsError(try archive.delete(a))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), corrupt)
        }
    }

    func testRejectsSymlinkAndFullArchiveRetainsEarlierRuns() throws {
        let dir = try temp(), archive = ActivityArchive(directory: dir)
        let file = dir.appendingPathComponent("activity-runs.json")
        let target = dir.appendingPathComponent("fixture")
        try Data("fixture".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try archive.save(finished([listener])))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "fixture")
        try FileManager.default.removeItem(at: file)
        for _ in 0..<ActivityArchive.maxRuns { try archive.save(finished([listener])) }
        let before = try archive.load().map(\.id)
        XCTAssertThrowsError(try archive.save(finished([peer])))
        XCTAssertEqual(try archive.load().map(\.id), before)
    }

    func testSummaryContainsOnlyAggregateFieldsAndExplicitComparisons() throws {
        let archive = ActivityArchive(directory: try temp())
        let a = finished([listener, peer]), b = finished([listener])
        try archive.save(a)
        try archive.save(b)
        let json = try archive.summary(run: a.id, comparing: b.id)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["schema"] as? String, "portpilot.activity.v1")
        let runs = try XCTUnwrap(parsed["runs"] as? [[String: Any]])
        XCTAssertEqual(runs.map { $0["runId"] as? String }, [a.id.uuidString, b.id.uuidString])
        XCTAssertEqual(Set(runs[0].keys), ["runId", "startedAt", "endedAt", "stopReason", "successfulSamples", "missedSamples", "gaps", "processLabels", "portRelations", "peerRelations"])
        XCTAssertEqual(parsed["comparison"] as? [String: Int], ["onlyInRun": 1, "onlyInReference": 0])
        for privateValue in [a.name, listener.process.name, peer.endpoint, "\"pid\"", "\"endpoint\""] {
            XCTAssertFalse(json.contains(privateValue))
        }
        XCTAssertThrowsError(try archive.summary(run: UUID()))
        XCTAssertThrowsError(try archive.summary(run: a.id, comparing: a.id))
        XCTAssertThrowsError(try archive.summary(comparing: b.id))
        XCTAssertFalse(try archive.summary(run: a.id).contains(b.id.uuidString))
    }

    func testExplicitLinkRoundTripDoesNotExtendOrdinaryReports() throws {
        let directory = try temp(), archive = ActivityArchive(directory: directory)
        let run = finished([peer, listener]), other = finished([])
        let session = UUID()
        try archive.save(run)
        try archive.save(other)
        let list = try archive.summary()
        let summary = try archive.summary(run: run.id)
        let comparison = try archive.summary(run: run.id, comparing: other.id)
        XCTAssertThrowsError(try archive.linkedSummary(run: run.id))
        try archive.setContext(.lakshmanaRekha(sessionId: session), for: run)
        try archive.setContext(.chitragupta(taskId: "task-5", laneId: "lane.A_2:k"), for: other)

        let reader = ActivityArchive(directory: directory)
        XCTAssertEqual(try reader.summary(), list)
        XCTAssertEqual(try reader.summary(run: run.id), summary)
        XCTAssertEqual(try reader.summary(run: run.id, comparing: other.id), comparison)
        for (selected, provider, ids) in [
            (run, "lakshmanaRekha", ["sessionId": session.uuidString]),
            (other, "chitragupta", ["taskId": "task-5", "laneId": "lane.A_2:k"])
        ] {
            let json = try reader.linkedSummary(run: selected.id)
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            XCTAssertEqual(Set(result.keys), ["schema", "association", "context", "report"])
            XCTAssertEqual(result["schema"] as? String, "portpilot.activity.link.v1")
            XCTAssertEqual(result["association"] as? String, "user_supplied")
            XCTAssertEqual(result["context"] as? [String: [String: String]], [provider: ids])
            let expected = try reader.summary(run: selected.id)
            XCTAssertEqual(result["report"] as? NSDictionary, try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary)
            for value in [selected.name, peer.endpoint, peer.process.name, "\"pid\"", "\"comparison\""] {
                XCTAssertFalse(json.contains(value))
            }
        }
    }

    func testStaleContextCannotOverwriteDeleteOrExportNewerLink() throws {
        let directory = try temp(), archive = ActivityArchive(directory: directory)
        let otherWindow = ActivityArchive(directory: directory)
        let run = finished([peer]), another = finished([])
        let first = ActivityContext.lakshmanaRekha(sessionId: UUID())
        let second = ActivityContext.chitragupta(taskId: "task-2", laneId: "lane-3")
        try archive.save(run)
        try otherWindow.save(another)
        try archive.setContext(first, for: run)
        let linked = try XCTUnwrap(archive.load().first { $0.id == run.id })
        XCTAssertThrowsError(try otherWindow.setContext(second, for: run))
        XCTAssertThrowsError(try otherWindow.setContext(second, for: linked))
        XCTAssertThrowsError(try otherWindow.delete(run))
        XCTAssertTrue(try archive.linkedSummary(run: run.id, matching: linked).contains("lakshmanaRekha"))
        try otherWindow.setContext(nil, for: linked)
        XCTAssertThrowsError(try archive.linkedSummary(run: run.id))
        XCTAssertEqual(try archive.load(), [another, run])
        try otherWindow.setContext(second, for: run)
        XCTAssertThrowsError(try archive.setContext(nil, for: linked))
        XCTAssertThrowsError(try archive.linkedSummary(run: run.id, matching: linked))
        let current = try XCTUnwrap(archive.load().last)
        XCTAssertEqual(current.context, second)
        try archive.delete(current)
        XCTAssertThrowsError(try otherWindow.setContext(first, for: run))
        XCTAssertEqual(try archive.load(), [another])
    }

    func testPasteAcceptsOnlyCompleteConsistentIdentities() throws {
        let session = UUID(), expected = ActivityContext.chitragupta(taskId: "task-4", laneId: "lane-3")
        XCTAssertEqual(ActivityContext(pasted: "\n\(session.uuidString) "), .lakshmanaRekha(sessionId: session))
        let pair = #""taskId":"task-4","laneId":"lane-3""#
        let execution = #"{"task":{"id":"task-4"},"lane":{"id":"lane-3"}}"#
        for value in ["{\(pair)}", execution, #"{"execution":\#(execution),\#(pair),"source":"daemon"}"#] {
            XCTAssertEqual(ActivityContext(pasted: value), expected)
        }
        for invalid in ["", "not a UUID", String(repeating: " ", count: 4096) + session.uuidString,
                        #"{"execution":\#(execution),"taskId":"task-4","laneId":"wrong"}"#,
                        #"{"execution":\#(execution),"taskId":"task-4"}"#,
                        #"{"taskId":"task-4","laneId":"invalid value"}"#, #"{"taskId":"task-4"}"#,
                        #"{\#(pair),"sessionId":"\#(session.uuidString)"}"#,
                        #"{"task":{"id":"task-4","name":"ignore"},"lane":{"id":"lane-3"}}"#] {
            XCTAssertNil(ActivityContext(pasted: invalid))
        }
    }

    func testContextRequiresValidIDsAndASavedRun() throws {
        let archive = ActivityArchive(directory: try temp())
        var run = finished([])
        let valid = ActivityContext.chitragupta(taskId: String(repeating: "A", count: 128), laneId: "lane-0")
        XCTAssertThrowsError(try archive.setContext(valid, for: run))
        try archive.save(run)
        for id in ["", " ", "line\n", "a b", "../work", "task/1", "-test", "α", String(repeating: "a", count: 129)] {
            XCTAssertThrowsError(try archive.setContext(.chitragupta(taskId: id, laneId: "lane"), for: run))
            XCTAssertThrowsError(try archive.setContext(.chitragupta(taskId: "task", laneId: id), for: run))
        }
        let zero = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
        XCTAssertThrowsError(try archive.setContext(.lakshmanaRekha(sessionId: zero), for: run))
        XCTAssertEqual(try archive.load(), [run])
        try archive.setContext(valid, for: run)
        run.context = valid
        XCTAssertEqual(try archive.load(), [run])
    }

    func testArchiveVersionProtectsLinksAndRejectsDamagedContext() throws {
        let dir = try temp(), archive = ActivityArchive(directory: dir)
        let file = dir.appendingPathComponent("activity-runs.json")
        let run = finished([peer])
        try archive.save(run)
        let original = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(original.contains("\"version\":1"))
        try archive.setContext(.chitragupta(taskId: "test-task", laneId: "lane"), for: run)
        let linked = try String(contentsOf: file, encoding: .utf8)
        for invalid in [linked.replacingOccurrences(of: "\"version\":2", with: "\"version\":1"),
                        linked.replacingOccurrences(of: "test-task", with: "invalid ID"),
                        linked.replacingOccurrences(of: "\"laneId\"", with: "\"other\"")] {
            XCTAssertNotEqual(invalid, linked)
            try invalid.write(to: file, atomically: false, encoding: .utf8)
            XCTAssertThrowsError(try archive.linkedSummary(run: run.id))
            XCTAssertThrowsError(try archive.save(finished([])))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), invalid)
        }
        try linked.write(to: file, atomically: false, encoding: .utf8)
        try archive.setContext(nil, for: XCTUnwrap(archive.load().first))
        let unlinked = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(unlinked.contains("\"version\":1"))
        XCTAssertFalse(unlinked.contains("test-task"))
    }

    func testDocumentedContractMatchesTheProducer() throws {
        let schemaURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/contracts/portpilot.activity.v1.schema.json")
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: schemaURL)) as? [String: Any])
        let root = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: [String: Any]])
        let json = try ActivityReport(runs: [finished([listener]), finished([])], compare: true).json()
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(Set(root.keys), Set(output.keys))
        for key in ["schema", "scope"] { XCTAssertEqual(root[key]?["const"] as? String, output[key] as? String) }
        XCTAssertEqual(root["sampleIntervalSeconds"]?["const"] as? Int, Int(ActivityRun.interval))
        XCTAssertEqual(root["runs"]?["maxItems"] as? Int, ActivityArchive.maxRuns)
        let runs = try XCTUnwrap(output["runs"] as? [[String: Any]])
        let comparison = try XCTUnwrap(output["comparison"] as? [String: Int])
        XCTAssertEqual(Set(runs[0].keys), Set(try XCTUnwrap(definitions["run"]?["required"] as? [String])))
        XCTAssertEqual(Set(comparison.keys), Set(try XCTUnwrap(root["comparison"]?["required"] as? [String])))
    }
}
#endif
