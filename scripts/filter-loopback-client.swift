// Disposable client for filter_loopback.py. A stable PID issues fresh TCP connections.
// Use Network.framework so NEFilterSocketFlow can provide a remote hostname.
import Foundation
import Network

let ip = "127.0.0.1"
let names = ["blocked.portpilot.test", "sibling.portpilot.test"]

func mappedToLoopback(_ name: String) -> Bool {
    guard names.contains(name), let hosts = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) else {
        return false
    }
    let addresses = hosts.split(separator: "\n").compactMap { line -> Substring? in
        let fields = line.prefix { $0 != "#" }.lowercased().split(whereSeparator: { $0.isWhitespace })
        return fields.dropFirst().contains(where: { $0 == name || $0 == name + "." }) ? fields.first : nil
    }
    return !addresses.isEmpty && addresses.allSatisfy { $0 == ip }
}

let ports = CommandLine.arguments.dropFirst().compactMap { UInt16($0) }
guard CommandLine.arguments.count == 3, ports.count == 2, ports[0] != ports[1],
      ports.allSatisfy({ $0 > 1023 }) else { exit(2) }
let queue = DispatchQueue(label: "portpilot.loopback.fixture")
var anchor: NWConnection?
var current: NWConnection?
while let command = readLine() {
    let fields = command.split(separator: " ").map(String.init)
    if fields.first == "anchor" {
        guard let anchor, fields.count == 2, fields[1].utf8.count == 32 else { exit(2) }
        anchor.send(content: Data(fields[1].utf8), completion: .contentProcessed { _ in })
        continue
    }
    current?.cancel()
    current = nil
    if command == "cancel" { continue }
    guard fields.count == 2, fields[1].utf8.count == 32 else { exit(2) }
    let control = fields[0] == "control"
    let name = control ? ip : fields[0]
    let port = ports[control ? 1 : 0]
    guard name == ip || mappedToLoopback(name) else {
        fputs("Named checks require both fixture names mapped only to 127.0.0.1 in the isolated account's /etc/hosts.\n", stderr)
        exit(2)
    }
    let params = NWParameters.tcp
    params.requiredInterfaceType = .loopback
    (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
    let connection = NWConnection(host: NWEndpoint.Host(name), port: NWEndpoint.Port(rawValue: port)!, using: params)
    connection.start(queue: queue)
    connection.send(content: Data(fields[1].utf8), completion: .contentProcessed { _ in })
    if anchor == nil { anchor = connection } else { current = connection }
}
current?.cancel()
anchor?.cancel()
