#if os(macOS)
import Foundation
import Network

enum ActivitySampler {
    enum Failure: Error { case incomplete }

    // Separate -iTCP and -iUDP selectors make lsof exit 1 if either transport is absent.
    static let arguments = ["-i", "-P", "-n", "-F0pcfPnT", "-Ts"]

    static func sample() throws -> Set<ActivityLink> {
        let output = try PortManager().runCommand("/usr/sbin/lsof", arguments: arguments, emptyResultExitStatus: 1)
        return try parse(output)
    }

    /// lsof field mode emits NUL-delimited values and one newline per process or descriptor.
    /// The two sides of a socket are peers. Its direction cannot be inferred from this sample.
    static func parse(_ output: String) throws -> Set<ActivityLink> {
        if output.isEmpty { return [] }
        guard output.hasSuffix("\0\n") else { throw Failure.incomplete }
        var process: ActivityLink.Process?
        var links = Set<ActivityLink>()
        var needsFile = false
        for line in output.split(separator: "\n") {
            guard line.last == "\0" else { throw Failure.incomplete }
            let fields = line.split(separator: "\0")
            func value(_ key: Character) -> String? {
                fields.first(where: { $0.first == key }).map { String($0.dropFirst()) }
            }
            switch fields.first?.first {
            case "p":
                guard !needsFile, let number = value("p"), let pid = Int(number), pid > 0,
                      let name = value("c"), !name.isEmpty, name.utf8.count <= 256 else { throw Failure.incomplete }
                process = .init(pid: pid, name: name)
                needsFile = true
            case "f":
                guard let process, let transport = value("P"), !transport.isEmpty else { throw Failure.incomplete }
                needsFile = false
                guard transport == "TCP" || transport == "UDP" else { continue }
                guard let name = value("n"), !name.isEmpty else { throw Failure.incomplete }
                let tcp = transport == "TCP"
                if let arrow = name.range(of: "->") {
                    let peer = String(name[arrow.upperBound...])
                    guard numericPeer(peer) else { throw Failure.incomplete }
                    links.insert(.init(process: process, kind: tcp ? .tcpPeer : .udpPeer, endpoint: peer))
                } else {
                    if tcp {
                        guard let state = fields.first(where: { $0.hasPrefix("TST=") }) else { throw Failure.incomplete }
                        guard state == "TST=LISTEN" else { continue }
                    }
                    guard let colon = name.lastIndex(of: ":") else { throw Failure.incomplete }
                    let port = name[name.index(after: colon)...]
                    if !tcp && (port == "*" || port == "0") { continue }
                    guard let number = UInt16(port), number > 0 else { throw Failure.incomplete }
                    links.insert(.init(process: process, kind: tcp ? .tcpPort : .udpPort, endpoint: String(number)))
                }
            default:
                throw Failure.incomplete
            }
        }
        guard process != nil, !needsFile else { throw Failure.incomplete }
        return links
    }

    private static func numericPeer(_ endpoint: String) -> Bool {
        guard endpoint.utf8.count <= 128, let colon = endpoint.lastIndex(of: ":"),
              let port = UInt16(endpoint[endpoint.index(after: colon)...]), port > 0 else { return false }
        let host = endpoint[..<colon]
        if host.first == "[", host.last == "]" {
            return IPv6Address(String(host.dropFirst().dropLast())) != nil
        }
        return IPv4Address(String(host)) != nil
    }
}
#endif
