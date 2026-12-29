import Foundation

/// Observation is scoped to the selected source. No system proxy, trust or routing changes.
public enum HTTPInspectionMode: Sendable {
    case off
    case metadata
    case includingPaths
    case details

    public var includesPaths: Bool { self == .includingPaths || self == .details }
}

public struct HTTPExchange: Identifiable, Sendable {
    public let id: UUID
    /// Ephemeral ID of the observed TCP pair. Never a PID or a process identity.
    public let connectionID: UUID
    public let startedAt: Date
    public let method: String
    public let usesTLS: Bool
    /// Origin path only, when explicitly requested. Even a path can be sensitive.
    public fileprivate(set) var path: String?
    public fileprivate(set) var status: Int?
    public fileprivate(set) var headerMilliseconds: Double?
    public fileprivate(set) var interrupted = false

    public var pending: Bool { status == nil && !interrupted }
    public var isError: Bool { (status ?? 0) >= 400 }

    static func summaryPath(_ target: some StringProtocol) -> String {
        let value = target.prefix { $0 != "?" && $0 != "#" && $0 != ";" }
        return String(value.prefix(160)) + (value.count > 160 ? "…" : "")
    }
}

/// A session-scoped capability. Consumers can neither start listeners nor access
/// another session. Capture choices are fixed before the reader is handed out.
public struct HTTPInspectionReader {
    private let read: () -> HTTPInspectionSnapshot?

    internal init(read: @escaping () -> HTTPInspectionSnapshot?) {
        self.read = read
    }

    /// nil means the session ended or inspection was never enabled.
    public func snapshot() -> HTTPInspectionSnapshot? { read() }
}

/// A session can have failed TLS connections and stopped decoders alongside successful requests.
public enum HTTPInspectionGap: Error, Sendable {
    case likelyTLS, unsupported, limit, incomplete, upgraded, clientTLS, targetTLS, targetUnavailable, serviceGap
}

public struct HTTPInspectionSnapshot: Sendable {
    /// Oldest observation first. Services report completed responses.
    public let exchanges: [HTTPExchange]
    public let evicted: Int
    public let gaps: [HTTPInspectionGap: Int]

    public struct Window: Sendable {
        public let responses: Int
        public let errors: Int
        public let pending: Int
        public let interrupted: Int
        public let medianHeaderMilliseconds: Double?
        public let slowestHeaderMilliseconds: Double?

        fileprivate init(_ rows: [HTTPExchange]) {
            let times = rows.compactMap(\.headerMilliseconds).sorted()
            responses = times.count
            errors = rows.filter(\.isError).count
            pending = rows.filter(\.pending).count
            interrupted = rows.filter(\.interrupted).count
            slowestHeaderMilliseconds = times.last
            let mid = times.count / 2
            medianHeaderMilliseconds = times.isEmpty ? nil :
                (times[(times.count - 1) / 2] + times[mid]) / 2
        }
    }

    /// Only TCP pairs represented in retained HTTP records, never a count of open sockets.
    public struct Connection: Identifiable, Sendable {
        public let id: UUID
        public let window: Window
    }

    /// Most recently observed request first. Use the same IDs to select exchanges.
    public var connections: [Connection] {
        let grouped = Dictionary(grouping: exchanges, by: \.connectionID)
        var seen = Set<UUID>()
        return exchanges.reversed().compactMap { row in
            guard seen.insert(row.connectionID).inserted, let rows = grouped[row.connectionID] else { return nil }
            return Connection(id: row.connectionID, window: Window(rows))
        }
    }

    /// Group by request start. No causal or PID attribution.
    public func comparison(at observation: Date) -> (before: Window, after: Window) {
        (Window(exchanges.filter { $0.startedAt < observation }),
         Window(exchanges.filter { $0.startedAt >= observation }))
    }
}

/// One bounded session history shared by all of its connections. Views take snapshots
/// at their own cadence, so an active service cannot enqueue a UI task per request.
final class HTTPInspectionBuffer {
    static let capacity = 200
    static let bodyBudget = 16 * 1_048_576
    let mode: HTTPInspectionMode
    private let lock = NSLock()
    private var entries: [HTTPExchange] = []
    private var contents: [UUID: HTTPExchangeDetails] = [:]
    private var retainedBytes = 0
    private var gaps: [HTTPInspectionGap: Int] = [:]
    private var evicted = 0

    init(mode: HTTPInspectionMode) { self.mode = mode }

    func snapshot(includingPaths: Bool = false) -> HTTPInspectionSnapshot {
        lock.lock()
        var rows = entries
        let omitted = evicted
        let issues = gaps
        lock.unlock()
        if !includingPaths && mode.includesPaths {
            for i in rows.indices { rows[i].path = nil }
        }
        return HTTPInspectionSnapshot(exchanges: rows, evicted: omitted, gaps: issues)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        contents.removeAll()
        retainedBytes = 0
        // A stopped decoder cannot resume when the list is cleared. Keep lifetime
        // coverage warnings so opaque connections never appear newly inspectable.
        evicted = 0
    }

    func begin(id: UUID, connectionID: UUID, at date: Date, method: String, path: String?,
               usesTLS: Bool, details: HTTPExchangeDetails? = nil, status: Int? = nil, headerMilliseconds: Double? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if entries.count == Self.capacity {
            let oldest = entries.removeFirst()
            retainedBytes -= contents.removeValue(forKey: oldest.id)?.retainedBytes ?? 0
            evicted += 1
        }
        entries.append(HTTPExchange(id: id, connectionID: connectionID, startedAt: date, method: method,
                                    usesTLS: usesTLS, path: mode.includesPaths ? path : nil, status: status,
                                    headerMilliseconds: headerMilliseconds))
        if mode == .details, let details {
            contents[id] = details
            retainedBytes += details.retainedBytes
            enforceBudget(keeping: id)
        }
    }

    func receivedHeaders(id: UUID, status: Int, milliseconds: Double, response: HTTPMessageDetail? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let i = entries.lastIndex(where: { $0.id == id }) else { return }
        entries[i].status = status
        entries[i].headerMilliseconds = milliseconds
        if let response { contents[id]?.response = response }
    }

    func informational(id: UUID, message: HTTPMessageDetail) {
        lock.lock()
        defer { lock.unlock() }
        guard let count = contents[id]?.informational.count else { return }
        if count < 4 { contents[id]?.informational.append(message) }
        else { contents[id]?.omittedInformational += 1 }
    }

    func details(for id: UUID) -> HTTPExchangeDetails? {
        lock.lock()
        defer { lock.unlock() }
        return contents[id]
    }

    func append(_ bytes: UnsafeRawBufferPointer, to id: UUID, fromClient: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let base = bytes.baseAddress else { return }
        updateMessage(id, fromClient: fromClient) { message in
            message.bodyByteCount += bytes.count
            let count = min(bytes.count, HTTPMessageDetail.bodyLimit - message.body.count)
            if count > 0 {
                message.body.append(base.assumingMemoryBound(to: UInt8.self), count: count)
                retainedBytes += count
            }
        }
        enforceBudget(keeping: id)
    }

    // Expire whole details, never splice a late body onto a different request.
    private func enforceBudget(keeping id: UUID) {
        guard retainedBytes > Self.bodyBudget else { return }
        for entry in entries where entry.id != id {
            guard let count = contents[entry.id]?.retainedBytes, count > 0 else { continue }
            retainedBytes -= count
            contents.removeValue(forKey: entry.id)
            if retainedBytes <= Self.bodyBudget { break }
        }
    }

    func endMessage(_ id: UUID, fromClient: Bool, state: HTTPMessageDetail.State,
                    trailers: [HTTPMessageDetail.Field]) {
        lock.lock()
        defer { lock.unlock() }
        updateMessage(id, fromClient: fromClient) { message in
            message.trailers = trailers
            message.state = state
        }
    }

    private func updateMessage(_ id: UUID, fromClient: Bool, _ update: (inout HTTPMessageDetail) -> Void) {
        guard contents[id] != nil else { return }
        if fromClient { update(&contents[id]!.request) }
        else if contents[id]?.response != nil { update(&contents[id]!.response!) }
    }

    func stopped(_ reason: HTTPInspectionGap, pending: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        gaps[reason, default: 0] += 1
        guard !pending.isEmpty else { return }
        for i in entries.indices where pending.contains(entries[i].id) {
            entries[i].interrupted = true
        }
    }
}
