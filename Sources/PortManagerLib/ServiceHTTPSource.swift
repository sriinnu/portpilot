#if os(macOS)
import Darwin
import Foundation

/// A development server can volunteer HTTP transactions after it terminates TLS.
/// The reader has no command channel and never opens a network listener.
public final class ServiceHTTPSource {
    public enum Failure: Error { case staleProcess, unavailable, wrongPeer }

    public let process: PortProcess
    private let stream: DispatchSourceRead
    private let lock = NSLock()
    private var retained: HTTPInspectionBuffer? = HTTPInspectionBuffer(mode: .details)
    private var history: HTTPInspectionBuffer? { lock.withLock { retained } }
    private var line = Data()

    public init(process: PortProcess) throws {
        guard process.protocolName.lowercased() == "tcp", (1...65535).contains(process.port),
              Self.isCurrent(process) else { throw Failure.staleProcess }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        do {
            try Self.connect(fd, to: process)
        } catch {
            close(fd)
            throw error
        }

        self.process = process
        stream = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "PortPilot.serviceHTTP"))
        stream.setCancelHandler { close(fd) }
        stream.setEventHandler { [weak self] in self?.receive(fd) }
        stream.activate()
    }

    private static func isCurrent(_ process: PortProcess) -> Bool {
        guard (2...Int(Int32.max)).contains(process.pid),
              let token = process.processIdentityToken else { return false }
        return PortManager().processIncarnationToken(pid: process.pid) == token
    }

    private static func connect(_ fd: Int32, to process: PortProcess) throws {
        let path = "/tmp/portpilot-dev-\(getuid())/\(process.pid)-\(process.port).sock"
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path),
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw Failure.unavailable }

        var uid: uid_t = 0, gid: gid_t = 0
        var pid: pid_t = -1
        var length = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
              pid == process.pid, isCurrent(process) else { throw Failure.wrongPeer }
    }

    deinit { stream.cancel() }
    /// Dropping the session also revokes readers. A remote EOF preserves the
    /// last observations for the open inspector without reconnecting to a new PID.
    public func disconnect() {
        stream.cancel()
        lock.withLock { retained = nil }
    }
    public var disconnected: Bool { stream.isCancelled }
    public func clear() { history?.clear() }
    public func details(for id: UUID) -> HTTPExchangeDetails? { history?.details(for: id) }
    public func reader(includingPaths: Bool = false) -> HTTPInspectionReader {
        HTTPInspectionReader { [weak self] in self?.history?.snapshot(includingPaths: includingPaths) }
    }

    private func receive(_ fd: Int32) {
        guard let history else { return }
        var bytes = [UInt8](repeating: 0, count: 65536)
        let count = read(fd, &bytes, bytes.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0, Self.isCurrent(process) else {
            if count != 0 || !line.isEmpty { history.stopped(.incomplete, pending: []) }
            line = Data()
            stream.cancel()
            return
        }

        var start = 0
        while start < count && !disconnected {
            let end = bytes[start..<count].firstIndex(of: 10) ?? count
            guard line.count + end - start <= 3 * 1_048_576 else {
                history.stopped(.limit, pending: [])
                line = Data()
                stream.cancel()
                return
            }
            line.append(contentsOf: bytes[start..<end])
            if end < count {
                if let event = try? JSONDecoder().decode(ServiceHTTPEvent.self, from: line),
                   event.port == process.port {
                    event.record(in: history)
                } else {
                    history.stopped(.serviceGap, pending: [])
                }
                line = Data()
            }
            start = end + 1
        }
    }
}

/// One bounded JSON line for a completed exchange. The peer PID comes from
/// the kernel. A PID, scheme or start line supplied as free text is never used.
struct ServiceHTTPEvent: Decodable {
    let port: Int
    let connection: UUID
    let started: Double
    let headerMs: Double
    let method: String
    let target: String
    let version: String
    let status: Int
    let tls: TLS?
    let request: Message
    let response: Message

    struct TLS: Decodable {
        let version: String
        let cipher: String
        let alpn: String?
    }

    struct Message: Decodable {
        let headers: [String]
        let body: Data
        let total: Int
        let complete: Bool

        func detail(_ startLine: String) -> HTTPMessageDetail? {
            guard headers.count <= 512, headers.count.isMultiple(of: 2),
                  headers.reduce(0, { $0 + $1.utf8.count }) <= 65536,
                  body.count <= HTTPMessageDetail.bodyLimit, total >= body.count else { return nil }
            var fields: [HTTPMessageDetail.Field] = []
            for index in stride(from: 0, to: headers.count, by: 2) {
                let name = headers[index], value = headers[index + 1]
                guard name.isToken, value.isSingleLine else { return nil }
                fields.append(.init(name: name, value: value))
            }
            return HTTPMessageDetail(startLine: startLine, headers: fields, body: body,
                                     bodyByteCount: total, state: complete ? .complete : .interrupted)
        }
    }

    func record(in history: HTTPInspectionBuffer) {
        guard method.isToken, method.utf8.count <= 32, ["1.0", "1.1"].contains(version),
              target.first == "/" || (method == "OPTIONS" && target == "*"),
              target.utf8.count <= 8192, target.utf8.allSatisfy({ (33...126).contains($0) }),
              (100...599).contains(status), (0...253402300799000).contains(started),
              (0...86_400_000).contains(headerMs),
              [tls?.version, tls?.cipher, tls?.alpn].compactMap({ $0 }).allSatisfy({ $0.utf8.count <= 128 && $0.isSingleLine }),
              let inbound = request.detail("\(method) \(HTTPMessageDetail.Field.maskQuery(target)) HTTP/\(version)"),
              let outbound = response.detail("HTTP/\(version) \(status)") else {
            history.stopped(.serviceGap, pending: [])
            return
        }
        let handshake = tls.map { HTTPHandshake(version: $0.version, cipherSuite: $0.cipher, applicationProtocol: $0.alpn) }
        let id = UUID()
        let details = HTTPExchangeDetails(id: id, clientTLS: handshake, serviceTLS: nil,
                                          request: inbound, response: outbound)
        history.begin(id: id, connectionID: connection, at: Date(timeIntervalSince1970: started / 1000),
                      method: method, path: HTTPExchange.summaryPath(target),
                      usesTLS: handshake != nil, details: details, status: status, headerMilliseconds: headerMs)
    }
}

private extension String {
    var isToken: Bool {
        !isEmpty && utf8.allSatisfy { byte in
            (33...126).contains(byte) && !"()<>@,;:\\\"/[]?={}".utf8.contains(byte)
        }
    }
    var isSingleLine: Bool { !utf8.contains(where: { $0 < 32 && $0 != 9 || $0 == 127 }) }
}
#endif
