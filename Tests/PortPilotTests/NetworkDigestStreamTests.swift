#if os(macOS)
import Darwin
import XCTest
@testable import PortManagerLib

final class NetworkDigestStreamTests: XCTestCase {
    private func withPair(_ body: (Int32, Int32) -> Void) {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else {
            return XCTFail("Could not create local socket pair")
        }
        defer { ends.forEach { _ = close($0) } }
        body(ends[0], ends[1])
    }

    func testReadWaitsForFinalFragmentAndEOF() {
        withPair { writer, reader in
            let prefix = Data(#"{"connections":"#.utf8)
            let suffix = Data("12}".utf8)
            XCTAssertTrue(NetworkDigestStream.write(prefix, to: writer, until: .now + .seconds(1)) { true })
            let finished = DispatchGroup()
            finished.enter()
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) {
                defer { finished.leave() }
                XCTAssertTrue(NetworkDigestStream.write(suffix, to: writer, until: .now + .seconds(1)) { true })
                XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            }
            XCTAssertEqual(NetworkDigestStream.read(from: reader), prefix + suffix)
            finished.wait()
        }
    }

    func testShortWritesAndInterruptedReadPreserveEveryByte() {
        withPair { writer, reader in
            let data = Data(#"{"connections":12}"#.utf8)
            var attempts = 0
            XCTAssertTrue(NetworkDigestStream.write(data, to: writer, until: .now + .seconds(1), transmit: {
                fd, buffer, length, flags in
                attempts += 1
                if attempts == 1 {
                    errno = EAGAIN
                    return -1
                }
                return send(fd, buffer, min(length, 3), flags)
            }, active: { true }))
            XCTAssertGreaterThan(attempts, 2)
            XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            var interrupted = false
            let result = NetworkDigestStream.read(from: reader) { fd, buffer, length, flags in
                if !interrupted {
                    interrupted = true
                    errno = EINTR
                    return -1
                }
                return recv(fd, buffer, length, flags)
            }
            XCTAssertTrue(interrupted)
            XCTAssertEqual(result, data)
        }
    }

    func testRevocationStopsTheNextFragment() {
        withPair { writer, reader in
            var active = true
            XCTAssertFalse(NetworkDigestStream.write(Data("{}".utf8), to: writer, until: .now + .seconds(1),
                transmit: { fd, buffer, _, flags in
                    active = false
                    return send(fd, buffer, 1, flags)
                }, active: { active }))
            XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            XCTAssertEqual(NetworkDigestStream.read(from: reader), Data("{".utf8))
        }
    }

    func testLargestAllowedFrameCrossesMultipleReads() {
        withPair { writer, reader in
            let data = Data((0..<4095).map { UInt8(truncatingIfNeeded: $0) })
            XCTAssertTrue(NetworkDigestStream.write(data, to: writer, until: .now + .seconds(1)) { true })
            XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            XCTAssertEqual(NetworkDigestStream.read(from: reader), data)
        }
    }

    func testRejectsOversizeFrameOnEitherSide() {
        withPair { writer, reader in
            let data = Data(repeating: 65, count: 4096)
            XCTAssertFalse(NetworkDigestStream.write(data, to: writer, until: .now + .seconds(1)) { true })
            XCTAssertEqual(data.withUnsafeBytes { send(writer, $0.baseAddress, $0.count, MSG_DONTWAIT) }, data.count)
            XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            XCTAssertNil(NetworkDigestStream.read(from: reader))
        }
    }

    func testValidJSONWithoutEOFTimesOut() {
        withPair { writer, reader in
            XCTAssertTrue(NetworkDigestStream.write(Data("{}".utf8), to: writer, until: .now + .seconds(1)) { true })
            XCTAssertNil(NetworkDigestStream.read(from: reader, until: .now + .milliseconds(25)))
        }
    }

    func testExpiredOrRevokedWriterSendsNothing() {
        withPair { writer, reader in
            let data = Data("{}".utf8)
            XCTAssertFalse(NetworkDigestStream.write(data, to: writer, until: .now) { true })
            XCTAssertFalse(NetworkDigestStream.write(data, to: writer, until: .now + .seconds(1)) { false })
            XCTAssertEqual(shutdown(writer, SHUT_WR), 0)
            XCTAssertNil(NetworkDigestStream.read(from: reader))
        }
    }
}
#endif
