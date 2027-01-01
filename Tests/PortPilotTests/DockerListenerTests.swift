import XCTest
@testable import PortManagerLib

/// Every query and action below is a synthetic closure. Never start the Docker CLI.
final class DockerListenerTests: XCTestCase {
    private let first = String(repeating: "a", count: 64)
    private let second = String(repeating: "b", count: 64)
    private let identity = "fixture"

    private func process(_ port: Int = 8080, transport: String = "tcp") -> PortProcess {
        PortProcess(port: port, protocolName: transport, pid: 80, user: "test",
                    command: "docker-proxy", processIdentityToken: identity)
    }

    private func snapshot(_ a: String, _ b: String?) -> ([String]) -> String? {
        { [first, second] args in
            if args.first == "ps", args.contains("--no-trunc") {
                return "\(first)|api|api-image|Up\n\(second)|db|db-image|Up"
            }
            if args == ["port", first] { return a }
            if args == ["port", second] { return b }
            XCTFail("Unexpected fixture command")
            return nil
        }
    }

    func testOneBackendWithMultiplePublishedPortsAndTransports() throws {
        let read = snapshot("8080/tcp -> 0.0.0.0:9080\n8080/tcp -> [::]:9080\n53/udp -> 127.0.0.1:8080",
                            "80/tcp -> [::1]:8080")
        let tcp = try XCTUnwrap(DockerListener(process()))
        let udp = try XCTUnwrap(DockerListener(process(transport: "UDP")))
        let another = try XCTUnwrap(DockerListener(process(9080)))
        XCTAssertEqual(Set([tcp, udp, another]).count, 3)
        XCTAssertEqual(tcp.currentContainer(identity: { _ in self.identity }, read: read)?.containerId, second)
        XCTAssertEqual(udp.currentContainer(identity: { _ in self.identity }, read: read)?.containerId, first)
        XCTAssertEqual(another.currentContainer(identity: { _ in self.identity }, read: read)?.containerId, first)
        XCTAssertNil(PortManager.lookupContainer(port: 8080, transport: nil, read: read))
    }

    func testInternalPortAndSimilarPublishedPortDoNotMatch() throws {
        let listener = try XCTUnwrap(DockerListener(process(80)))
        let read = snapshot("80/tcp -> 127.0.0.1:8080", "800/tcp -> [::1]:180")
        XCTAssertNil(listener.currentContainer(identity: { _ in self.identity }, read: read))
    }

    func testChangeDuringLookupAndAmbiguousOrIncompleteSnapshotsRefuseActions() throws {
        let listener = try XCTUnwrap(DockerListener(process()))
        let mapping = "443/tcp -> 127.0.0.1:8080"
        let refuse: ([String], TimeInterval) -> Bool = { _, _ in
            XCTFail("Refused control must never reach the executor")
            return false
        }
        for other in [nil, "80/tcp -> 127.0.0.2:8080", "bad mapping", "80/tcp -> 127.0.0.1:99999"] {
            XCTAssertEqual(listener.control(.restart, expectedID: first,
                                            identity: { _ in self.identity },
                                            read: snapshot(mapping, other), execute: refuse), .unverified)
        }
        let stable = snapshot(mapping, "")
        XCTAssertEqual(listener.control(.stop, expectedID: second, identity: { _ in self.identity },
                                        read: stable, execute: refuse), .unverified)
        var calls = 0
        XCTAssertEqual(listener.control(.stop, expectedID: first, identity: { _ in
            calls += 1
            return calls == 1 ? self.identity : "different"
        }, read: stable, execute: refuse), .unverified)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(listener.control(.stop, expectedID: first, identity: { _ in nil },
                                        read: { _ in XCTFail("No lookup expected"); return nil },
                                        execute: refuse), .unverified)
    }

    func testOnlyMatchingFullIdentityReachesExecutorAndItsResultIsPreserved() throws {
        let listener = try XCTUnwrap(DockerListener(process()))
        let read = snapshot("80/tcp -> :::8080", "")
        var requests: [[String]] = []
        let perform: ([String], TimeInterval) -> Bool = { args, seconds in
            requests.append(args)
            XCTAssertEqual(seconds, args[0] == "stop" ? 30 : 60)
            return args[0] == "stop"
        }
        for action in [DockerListener.Action.stop, .restart] {
            let result = listener.control(action, expectedID: first, identity: { _ in self.identity },
                                          read: read, execute: perform)
            XCTAssertEqual(result, action == .stop ? .succeeded : .failed)
        }
        XCTAssertEqual(requests, [["stop", first], ["restart", first]])
    }

    func testCacheKeyRequiresAnIdentifiableNetworkListener() {
        var row = process()
        let original = DockerListener(row)
        row.processIdentityToken = "new"
        XCTAssertNotEqual(original, DockerListener(row))
        row.processIdentityToken = nil
        XCTAssertNil(DockerListener(row))
        XCTAssertNil(DockerListener(process(0)))
        XCTAssertNil(DockerListener(process(transport: "unix")))
    }
}
