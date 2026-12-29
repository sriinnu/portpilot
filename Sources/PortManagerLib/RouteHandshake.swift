#if canImport(Network)
import Foundation

/// A route with site rules accepts a single named tunnel. Until the gateway
/// grants it, a retry or pipelined second request must not slip through.
struct RouteHandshake {
    enum Step: Equatable {
        case more
        case send(Data, host: String?)
        case established(Data)
        case unsupported
        case gatewayFailed
    }

    private enum Phase { case connect, reply, greeting, method, request, grant }
    private var phase: Phase
    private var buffer = Data()

    init(_ gateway: AgentRoute.Gateway) {
        phase = gateway == .http ? .connect : .greeting
    }

    mutating func receive(_ chunk: Data, fromClient: Bool) -> Step {
        let expectsClient = phase == .connect || phase == .greeting || phase == .request
        guard fromClient == expectsClient else { return fromClient ? .unsupported : .gatewayFailed }
        buffer.append(chunk)
        let bytes = buffer
        let result = parse(bytes)
        if result != .more { buffer = Data() }
        return result
    }

    private mutating func parse(_ bytes: Data) -> Step {
        switch phase {
        case .connect, .reply:
            let failure: Step = phase == .connect ? .unsupported : .gatewayFailed
            guard let end = bytes.range(of: Data([13, 10, 13, 10]))?.upperBound else {
                return bytes.count < 16_384 ? .more : failure
            }
            guard end <= 16_384, let header = String(data: bytes.prefix(end - 4), encoding: .ascii) else { return failure }
            let lines = header.components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
            let versions = ["HTTP/1.0", "HTTP/1.1"]
            if phase == .reply {
                guard parts.count >= 2, versions.contains(String(parts[0])),
                      parts[1].count == 3, let status = Int(parts[1]), (200...299).contains(status) else { return failure }
                return .established(bytes)
            }
            guard end == bytes.count, parts.count == 3, parts[0] == "CONNECT",
                  versions.contains(String(parts[2])) else { return failure }
            let authority = parts[1].split(separator: ":", omittingEmptySubsequences: false)
            guard authority.count == 2, let host = SiteFirewall.hostname(String(authority[0])),
                  authority[1].allSatisfy(\.isNumber), let port = UInt16(authority[1]), port > 0 else { return failure }
            var sawHost = false
            for line in lines.dropFirst() {
                let field = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard field.count == 2, !field[0].isEmpty,
                      field[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                      field[1].utf8.allSatisfy({ (32...126).contains($0) || $0 == 9 }) else { return failure }
                switch field[0].lowercased() {
                case "host":
                    let value = field[1].trimmingCharacters(in: .whitespaces).lowercased()
                    guard !sawHost, value == parts[1].lowercased() || value == authority[0].lowercased() else { return failure }
                    sawHost = true
                case "content-length", "transfer-encoding": return failure
                default: break
                }
            }
            phase = .reply
            return .send(bytes, host: host)

        case .greeting:
            guard bytes.count >= 2 else { return .more }
            guard bytes[0] == 5, bytes[1] > 0 else { return .unsupported }
            let size = 2 + Int(bytes[1])
            guard bytes.count >= size else { return .more }
            // Clients may also offer GSSAPI. Preserve the offer and require
            // the gateway itself to select no authentication.
            guard bytes.count == size, bytes.dropFirst(2).contains(0) else { return .unsupported }
            phase = .method
        case .method:
            guard bytes.count >= 2 else { return .more }
            guard bytes == Data([5, 0]) else { return .gatewayFailed }
            phase = .request
        case .request:
            guard bytes.count >= 5 else { return .more }
            guard bytes.starts(with: [5, 1, 0, 3]) else { return .unsupported }
            let count = Int(bytes[4])
            guard bytes.count >= count + 7 else { return .more }
            guard bytes.count == count + 7, !bytes.suffix(2).allSatisfy({ $0 == 0 }),
                  let host = SiteFirewall.hostname(String(decoding: bytes[5..<(5 + count)], as: UTF8.self)) else { return .unsupported }
            phase = .grant
            return .send(bytes, host: host)
        case .grant:
            guard bytes.count >= 5 else { return .more }
            guard bytes.starts(with: [5, 0, 0]) else { return .gatewayFailed }
            let needed: Int
            switch bytes[3] {
            case 1: needed = 10
            case 3: needed = 7 + Int(bytes[4])
            case 4: needed = 22
            default: return .gatewayFailed
            }
            return bytes.count >= needed ? .established(bytes) : .more
        }
        return .send(bytes, host: nil)
    }
}
#endif
