import Foundation
import Dispatch

/// Passive HTTP/1.x framing for a single TCP pair, confined to its relay queue.
/// Never decides what to send. On ambiguity, stop inspecting this connection.
final class HTTP1Observer {
    private struct Pending {
        let id: UUID
        let method: String
        let start: UInt64
    }

    private let history: HTTPInspectionBuffer
    let connectionID = UUID()
    private let requests: HTTPMessageStream
    private let responses: HTTPMessageStream
    var clientTLS: HTTPHandshake?
    var serviceTLS: HTTPHandshake?
    private var pending: [Pending] = []
    private var stopped = false

    init(history: HTTPInspectionBuffer) {
        self.history = history
        let capture = history.mode == .details ? history : nil
        requests = HTTPMessageStream(capture: capture, fromClient: true)
        responses = HTTPMessageStream(capture: capture, fromClient: false)
    }

    func observe(_ data: Data, fromClient: Bool, at date: Date = Date(),
                 uptime: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard !stopped, !data.isEmpty else { return }
        let stream = fromClient ? requests : responses
        do {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var cursor = 0
                while cursor < bytes.count {
                    if fromClient && stream.atStart && bytes[cursor] == 0x16 {
                        throw HTTPInspectionGap.likelyTLS
                    }
                    guard let head = try stream.read(bytes, cursor: &cursor, date: date, uptime: uptime)
                    else { continue }
                    if fromClient {
                        try request(head)
                    } else {
                        try response(head, uptime: uptime)
                    }
                }
            }
        } catch let reason as HTTPInspectionGap {
            stop(reason)
        } catch {
            stop(.unsupported)
        }
    }

    func endOfStream(fromClient: Bool) {
        guard !stopped else { return }
        let stream = fromClient ? requests : responses
        if !stream.finish() || (!fromClient && !pending.isEmpty) { stop(.incomplete) }
    }

    func finish(clean: Bool = true) {
        guard !stopped else { return }
        if clean {
            endOfStream(fromClient: true)
            endOfStream(fromClient: false)
        }
        guard !stopped else { return }
        if !pending.isEmpty || !requests.atStart || !responses.atStart {
            stop(.incomplete)
        } else {
            stopped = true
        }
    }

    private func stop(_ reason: HTTPInspectionGap) {
        stopped = true
        history.stopped(reason, pending: Set(pending.map(\.id)))
        pending.removeAll()
        requests.interrupt()
        responses.interrupt()
    }

    private func request(_ head: HTTPMessageStream.Head) throws {
        guard pending.count < 16 else { throw HTTPInspectionGap.limit }
        let parts = head.line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0",
              ["GET", "HEAD", "POST", "PUT", "DELETE", "OPTIONS", "PATCH", "TRACE"].contains(parts[0]),
              parts[1].first == "/" || (parts[0] == "OPTIONS" && parts[1] == "*"),
              parts[1].utf8.allSatisfy({ (33...126).contains($0) })
        else { throw HTTPInspectionGap.unsupported }
        let method = String(parts[0])
        let path = history.mode.includesPaths ? HTTPExchange.summaryPath(parts[1]) : nil
        let id = UUID()
        pending.append(Pending(id: id, method: method, start: head.uptime))
        let details = requests.begin(head, id: id).map {
            HTTPExchangeDetails(id: id, clientTLS: clientTLS, serviceTLS: serviceTLS, request: $0)
        }
        history.begin(id: id, connectionID: connectionID, at: head.date, method: method,
                      path: path, usesTLS: clientTLS != nil, details: details)
    }

    private func response(_ head: HTTPMessageStream.Head, uptime: UInt64) throws {
        let parts = head.line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard let request = pending.first, parts.count >= 2,
              parts[0] == "HTTP/1.1" || parts[0] == "HTTP/1.0",
              parts[1].utf8.count == 3, let status = Int(parts[1]), (100...599).contains(status)
        else { throw HTTPInspectionGap.unsupported }
        if status < 200 && status != 101 {
            if let message = responses.begin(head, id: request.id, noBody: true) {
                history.informational(id: request.id, message: message)
            }
            return
        }
        pending.removeFirst()
        let elapsed = uptime >= request.start ? uptime - request.start : 0
        let noBody = request.method == "HEAD" || status == 204 || status == 304 || status == 101
        let message = responses.begin(head, id: request.id, noBody: noBody)
        history.receivedHeaders(id: request.id, status: status,
                                milliseconds: Double(elapsed) / 1_000_000, response: message)
        if status == 101 { throw HTTPInspectionGap.upgraded }
    }
}

/// RFC 9112 sections 6–7, conservative subset. Only entity bytes reach capture.
private final class HTTPMessageStream {
    struct Head {
        let line: String
        let date: Date
        let uptime: UInt64
        var length: Int?
        var chunked = false
        var fields: [HTTPMessageDetail.Field] = []
    }
    private enum Phase {
        case headers, fixed(Int), chunkSize, chunk(Int), chunkCR, chunkLF, trailers, untilClose
    }
    private var phase = Phase.headers
    private var line: [UInt8] = []
    private var headerBytes = 0
    private var head: Head?
    private var startedAt = Date.distantPast
    private var startedUptime: UInt64 = 0
    private let capture: HTTPInspectionBuffer?
    private let fromClient: Bool
    private var activeID: UUID?
    private var trailers: [HTTPMessageDetail.Field] = []

    init(capture: HTTPInspectionBuffer?, fromClient: Bool) {
        self.capture = capture
        self.fromClient = fromClient
    }

    var atStart: Bool {
        if case .headers = phase { return headerBytes == 0 }
        return false
    }

    func finish() -> Bool {
        if case .untilClose = phase { endBody(.complete) }
        return atStart
    }

    func interrupt() {
        endBody(.interrupted)
        line.removeAll()
        head = nil
    }

    func begin(_ head: Head, id: UUID, noBody: Bool = false) -> HTTPMessageDetail? {
        if noBody { phase = .headers }
        else if head.chunked { phase = .chunkSize }
        else if let size = head.length { phase = size > 0 ? .fixed(size) : .headers }
        else { phase = fromClient ? .headers : .untilClose }
        guard capture != nil else { return nil }
        var line = head.line
        if fromClient, let space = line.lastIndex(of: " ") {
            line = HTTPMessageDetail.Field.maskQuery(String(line[..<space])) + line[space...]
        }
        var message = HTTPMessageDetail(startLine: line, headers: head.fields)
        if atStart { message.state = .complete }
        else { activeID = id }
        return message
    }

    private func body(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>) {
        if let activeID {
            capture?.append(UnsafeRawBufferPointer(rebasing: bytes[range]), to: activeID, fromClient: fromClient)
        }
    }

    private func endBody(_ state: HTTPMessageDetail.State) {
        if let activeID {
            capture?.endMessage(activeID, fromClient: fromClient, state: state, trailers: trailers)
        }
        activeID = nil
        trailers.removeAll()
        headerBytes = 0
        phase = .headers
    }

    /// Consumes at least one byte, returns a header block, or throws.
    func read(_ bytes: UnsafeRawBufferPointer, cursor: inout Int, date: Date,
              uptime: UInt64) throws -> Head? {
        switch phase {
        case .untilClose:
            body(bytes, cursor..<bytes.count)
            cursor = bytes.count
        case .fixed(let left), .chunk(let left):
            let n = min(left, bytes.count - cursor)
            body(bytes, cursor..<(cursor + n))
            cursor += n
            if case .fixed = phase {
                if n == left { endBody(.complete) }
                else { phase = .fixed(left - n) }
            } else {
                phase = n == left ? .chunkCR : .chunk(left - n)
            }
        case .chunkCR, .chunkLF:
            let byte = bytes[cursor]
            cursor += 1
            if case .chunkCR = phase {
                guard byte == 13 else { throw HTTPInspectionGap.unsupported }
                phase = .chunkLF
            } else {
                guard byte == 10 else { throw HTTPInspectionGap.unsupported }
                phase = .chunkSize
            }
        case .headers, .chunkSize, .trailers:
            if atStart { startedAt = date; startedUptime = uptime }
            guard let text = try readLine(bytes, cursor: &cursor) else { return nil }
            switch phase {
            case .headers:
                if text.isEmpty {
                    guard let complete = head else { throw HTTPInspectionGap.unsupported }
                    head = nil
                    headerBytes = 0
                    return complete
                } else if head == nil {
                    head = Head(line: text, date: startedAt, uptime: startedUptime)
                } else {
                    try field(text)
                }
            case .chunkSize:
                let hex = text.prefix { $0 != ";" }
                guard !hex.isEmpty, hex.utf8.count <= 16, hex.allSatisfy(\.isHexDigit),
                      let length = Int(hex, radix: 16) else { throw HTTPInspectionGap.unsupported }
                headerBytes = 0
                phase = length == 0 ? .trailers : .chunk(length)
            case .trailers:
                if text.isEmpty { endBody(.complete) }
                else { try field(text) }
            default: break
            }
        }
        return nil
    }

    private func readLine(_ bytes: UnsafeRawBufferPointer, cursor: inout Int) throws -> String? {
        while cursor < bytes.count {
            let byte = bytes[cursor]
            cursor += 1
            headerBytes += 1
            guard headerBytes <= 16_384, line.count <= 8_192 else { throw HTTPInspectionGap.limit }
            if byte == 10 {
                guard line.last == 13 else { throw HTTPInspectionGap.unsupported }
                let text = String(decoding: line.dropLast(), as: UTF8.self)
                line.removeAll(keepingCapacity: true)
                return text
            }
            guard line.last != 13, byte == 13 || byte == 9 || (byte >= 32 && byte != 127)
            else { throw HTTPInspectionGap.unsupported }
            line.append(byte)
        }
        return nil
    }

    private func field(_ text: String) throws {
        guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else {
            throw HTTPInspectionGap.unsupported
        }
        let name = text[..<colon]
        guard name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || "!#$%&'*+-.^_`|~".utf8.contains($0) })
        else { throw HTTPInspectionGap.unsupported }
        let field = name.lowercased()
        let framing = field == "content-length" || field == "transfer-encoding"
        guard capture != nil || framing else { return }
        let value = text[text.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if capture != nil {
            guard (head?.fields.count ?? trailers.count) < 256 else { throw HTTPInspectionGap.limit }
            let item = HTTPMessageDetail.Field(name: String(name), value: value)
            if head != nil { head?.fields.append(item) }
            else { trailers.append(item) }
        }
        guard framing else { return }
        guard head?.length == nil, head?.chunked == false else { throw HTTPInspectionGap.unsupported }
        if field == "content-length" {
            guard value.utf8.allSatisfy({ (48...57).contains($0) }), let size = Int(value)
            else { throw HTTPInspectionGap.unsupported }
            head?.length = size
        } else {
            guard value.lowercased() == "chunked" else { throw HTTPInspectionGap.unsupported }
            head?.chunked = true
        }
    }
}
