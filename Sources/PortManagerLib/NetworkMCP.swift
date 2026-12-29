#if os(macOS)
import Foundation
import Darwin

/// Closed schema. No addresses, labels, HTTP strings, PIDs or identifiers from the network.
private struct NetworkDigest: Codable {
    let policy: RelayPolicy
    let connections: Int
    let individuallyPaused: Int
    let bytesToTargetOnOpenFlows: UInt64
    let bytesToClientOnOpenFlows: UInt64
    let denyRules: Int
    let recordingEvents: Bool
    let evictedEvents: Int
    let recentEvents: [RelayEvent.Kind]
    let retainedHTTPRequests: Int?
    let retainedHTTPErrors: Int?
    let httpGaps: Int?

    init(_ snapshot: RelaySnapshot, _ http: HTTPInspectionSnapshot?) {
        policy = snapshot.policy
        connections = snapshot.flows.count
        individuallyPaused = snapshot.flows.filter(\.paused).count
        bytesToTargetOnOpenFlows = snapshot.flows.reduce(0) { $0 + $1.toTarget }
        bytesToClientOnOpenFlows = snapshot.flows.reduce(0) { $0 + $1.toClient }
        denyRules = snapshot.deniedSources.count
        recordingEvents = snapshot.recording
        evictedEvents = snapshot.evicted
        recentEvents = snapshot.events.suffix(24).map(\.kind)
        retainedHTTPRequests = http?.exchanges.count
        retainedHTTPErrors = http?.exchanges.filter(\.isError).count
        httpGaps = http?.gaps.values.reduce(0, +)
    }
}

/// One local, read-only view for the same OS user. No client-supplied request is read.
public final class NetworkGrant {
    public let id: UUID
    public let expires: Date
    private let stream: DispatchSourceRead
    private let deadline: ContinuousClock.Instant

    public init(manager: TCPProxyManager, session: UUID) throws {
        guard manager.getSession(id: session)?.isActive == true else { throw RelayControlError.unavailable }
        let id = UUID()
        self.id = id
        expires = Date().addingTimeInterval(600)
        deadline = .now + .seconds(600)
        let directory = Self.directory(id)
        guard mkdir(directory, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let fd: Int32
        do {
            fd = try Self.openSocket(id, bindListener: true)
        } catch {
            rmdir(directory)
            throw error
        }
        let queue = DispatchQueue(label: "PortPilot.NetworkGrant")
        stream = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        stream.setCancelHandler {
            close(fd)
            unlink(directory + "/snapshot")
            rmdir(directory)
        }
        stream.setEventHandler { [weak self, weak manager] in
            guard let self, self.active, let manager, let snapshot = manager.networkSnapshot(id: session) else {
                self?.revoke()
                return
            }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            defer { close(peer) }
            var on: Int32 = 1
            guard Self.sameUser(peer), fcntl(peer, F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0 else { return }
            let digest = NetworkDigest(snapshot, manager.httpReader(id: session).snapshot())
            guard let data = try? JSONEncoder().encode(digest), data.count < 4096, self.active,
                  manager.getSession(id: session)?.isActive == true else { return }
            _ = data.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        }
        stream.activate()
        queue.asyncAfter(deadline: .now() + 600) { [weak self] in self?.revoke() }
    }

    private static func directory(_ id: UUID) -> String { "/tmp/pp-\(getuid())-\(id.uuidString)" }

    private static func sameUser(_ fd: Int32) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        return getpeereid(fd, &user, &group) == 0 && user == getuid()
    }

    private static func openSocket(_ id: UUID, bindListener: Bool) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array((directory(id) + "/snapshot").utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw CocoaError(.fileReadInvalidFileName) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayControlError.unavailable }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer -> Int32 in
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return -1 }
                let length = socklen_t(MemoryLayout<sockaddr_un>.size)
                if bindListener {
                    guard Darwin.bind(fd, pointer, length) == 0,
                          chmod(directory(id) + "/snapshot", 0o600) == 0 else { return -1 }
                    return Darwin.listen(fd, 4)
                }
                return Darwin.connect(fd, pointer, length)
            }
        }
        guard status == 0 else {
            close(fd)
            if bindListener { unlink(directory(id) + "/snapshot") }
            throw RelayControlError.unavailable
        }
        return fd
    }

    fileprivate static func fetch(_ id: UUID) -> String? {
        guard let fd = try? openSocket(id, bindListener: false) else { return nil }
        defer { close(fd) }
        var state = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard sameUser(fd), poll(&state, 1, 1000) > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = recv(fd, &bytes, bytes.count, 0)
        guard count > 0, count < bytes.count,
              let value = try? JSONDecoder().decode(NetworkDigest.self, from: Data(bytes.prefix(count))),
              let json = try? JSONEncoder().encode(value) else { return nil }
        return String(decoding: json, as: UTF8.self)
    }

    public var active: Bool { !stream.isCancelled && ContinuousClock.now < deadline }
    public func revoke() { stream.cancel() }
    deinit { revoke() }
}

/// A stdio client cannot choose a listener or change policy through a tool call.
public struct NetworkMCP {
    private enum Phase { case new, negotiating, ready }
    private var phase = Phase.new
    private let grant: UUID

    public init(grant: UUID) { self.grant = grant }

    public mutating func run(input: FileHandle = .standardInput, output: FileHandle = .standardOutput) throws {
        var line = Data()
        // A pipe can stay open between requests. Read whatever has arrived without waiting for a full buffer.
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(input.fileDescriptor, &chunk, chunk.count)
            if count == 0 { return }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CocoaError(.fileReadUnknown) }
            for byte in chunk.prefix(count) {
                if byte == 10 {
                    if let response = reply(line) {
                        try output.write(contentsOf: response + Data([10]))
                    }
                    line.removeAll(keepingCapacity: true)
                } else if line.count < 65536 {
                    line.append(byte)
                } else {
                    throw CocoaError(.fileReadTooLarge)
                }
            }
        }
    }

    mutating func reply(_ data: Data) -> Data? {
        var id: Any = NSNull()
        func respond(_ key: String, _ payload: Any) -> Data? {
            try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, key: payload])
        }
        func error(_ code: Int, _ message: String) -> Data? {
            respond("error", ["code": code, "message": message])
        }
        guard let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            return error(-32700, "Parse error")
        }
        guard let request = value as? [String: Any], request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return error(-32600, "Invalid request") }
        guard let requestID = request["id"] else {
            if method == "notifications/initialized", phase == .negotiating { phase = .ready }
            return nil
        }
        guard requestID is String || (requestID is Int && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID()) else {
            return error(-32600, "Invalid id")
        }
        id = requestID
        let params = request["params"] as? [String: Any]
        if method == "ping" { return respond("result", [String: Any]()) }
        if method == "initialize", phase == .new {
            guard params?["protocolVersion"] is String else { return error(-32602, "Missing protocol version") }
            phase = .negotiating
            return respond("result", ["protocolVersion": "2025-11-25",
                "serverInfo": ["name": "portpilot-network", "version": "1.0.0"],
                "capabilities": ["tools": ["listChanged": false]]] as [String: Any])
        }
        guard phase == .ready else { return error(-32002, "Initialize first") }
        let name = "portpilot_network_summary"
        switch method {
        case "tools/list":
            let tool: [String: Any] = [
                "name": name,
                "description": "Read one managed listener's policy, counts and latest event kinds, oldest first. Open flow byte counts exclude closed connections. HTTP counts cover retained records only.",
                "inputSchema": ["type": "object", "properties": [String: Any](), "additionalProperties": false] as [String: Any],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ]
            return respond("result", ["tools": [tool]])
        case "tools/call":
            guard params?["name"] as? String == name, params?["arguments"] == nil ||
                (params?["arguments"] as? [String: Any])?.isEmpty == true else { return error(-32602, "Invalid tool or arguments") }
            let digest = NetworkGrant.fetch(grant)
            return respond("result", ["content": [["type": "text", "text": digest ?? "Share unavailable, expired or revoked."]],
                                      "isError": digest == nil] as [String: Any])
        default: return error(-32601, "Method not found")
        }
    }
}
#endif
