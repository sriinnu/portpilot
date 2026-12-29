import Foundation

// MARK: - Docker CLI Access
// The app used to shell out to a hardcoded /usr/local/bin/docker with
// waitUntilExit-then-read pipes and try?-swallowed launch errors. This façade
// routes every docker call through the safe runner (drain-before-wait, real
// timeout, honest exit status) and resolves the binary like a person would.

/// One running container, as `docker ps` reports it. Lives in the lib so
/// the lookup and the model travel together.
public struct DockerInfo: Identifiable, Equatable, Sendable {
    public let containerId: String
    public let containerName: String
    public let imageName: String
    public let status: String
    public var id: String { containerId }

    public init(containerId: String, containerName: String, imageName: String, status: String) {
        self.containerId = containerId
        self.containerName = containerName
        self.imageName = imageName
        self.status = status
    }
}

/// A Docker backend PID can publish different containers on different ports.
struct DockerListener: Hashable, Sendable {
    let pid: Int
    let incarnation: String
    let port: Int
    let transport: String

    init?(_ process: PortProcess) {
        let proto = process.protocolName.lowercased()
        guard (2...Int(Int32.max)).contains(process.pid), (1...65535).contains(process.port),
              proto == "tcp" || proto == "udp",
              let token = process.processIdentityToken, !token.isEmpty else { return nil }
        pid = process.pid
        incarnation = token
        port = process.port
        transport = proto
    }

    /// Check both sides of the asynchronous Docker query. This still leaves
    /// a race between the final check and Docker accepting a command.
    func currentContainer(
        identity: (Int) -> String? = { PortManager().processIncarnationToken(pid: $0) },
        read: ([String]) -> String? = { PortManager.dockerRun($0) }
    ) -> DockerInfo? {
        guard identity(pid) == incarnation,
              let info = PortManager.lookupContainer(port: port, transport: transport, read: read),
              identity(pid) == incarnation else { return nil }
        return info
    }

    enum Action: String, Sendable { case stop, restart }
    enum Result: Sendable { case unverified, failed, succeeded }

    func control(
        _ action: Action, expectedID: String,
        identity: (Int) -> String? = { PortManager().processIncarnationToken(pid: $0) },
        read: ([String]) -> String? = { PortManager.dockerRun($0) },
        execute: ([String], TimeInterval) -> Bool = { PortManager.dockerRunQuiet($0, timeout: $1) }
    ) -> Result {
        guard currentContainer(identity: identity, read: read)?.containerId == expectedID else { return .unverified }
        let ok = execute([action.rawValue, expectedID], action == .stop ? 30 : 60)
        return ok ? .succeeded : .failed
    }
}

extension PortManager {
    public static func getContainerInfo(forPort port: Int) -> DockerInfo? {
        lookupContainer(port: port, transport: nil) { dockerRun($0) }
    }

    /// Match only the published host side of "80/tcp -> 127.0.0.1:8080".
    /// A snapshot without a host address cannot select between two containers
    /// publishing the same transport and port on different interfaces.
    static func lookupContainer(port: Int, transport: String?, read: ([String]) -> String?) -> DockerInfo? {
        guard (1...65535).contains(port),
              let listing = read(["ps", "--no-trunc", "--format", "{{.ID}}|{{.Names}}|{{.Image}}|{{.Status}}"])
        else { return nil }
        var result: DockerInfo?
        for line in listing.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit) else { return nil }
            let id = String(parts[0])
            guard let mappings = read(["port", id]) else { return nil }
            var matches = false
            for mapping in mappings.split(separator: "\n") {
                let fields = mapping.split(whereSeparator: { $0.isWhitespace })
                guard fields.count == 3, fields[1] == "->" else { return nil }
                let target = fields[0].split(separator: "/", omittingEmptySubsequences: false)
                guard target.count == 2, let internalPort = UInt16(target[0]), internalPort > 0,
                      let colon = fields[2].lastIndex(of: ":"), colon != fields[2].startIndex,
                      let published = UInt16(fields[2][fields[2].index(after: colon)...]), published > 0
                else { return nil }
                let proto = target[1].lowercased()
                if published == port && (transport == nil || proto == transport) { matches = true }
            }
            if matches {
                guard result == nil else { return nil }
                result = DockerInfo(containerId: id, containerName: String(parts[1]),
                                    imageName: String(parts[2]), status: String(parts[3]))
            }
        }
        return result
    }

    /// Candidate docker binaries in preference order. Docker Desktop and
    /// OrbStack both symlink into /usr/local/bin; Homebrew's docker-cli
    /// installs to /opt/homebrew/bin (arm) or /usr/local/bin (intel); some
    /// setups expose /usr/bin/docker.
    public static let dockerBinaryCandidates = [
        "/usr/local/bin/docker",
        "/opt/homebrew/bin/docker",
        "/usr/bin/docker"
    ]

    /// First installed docker binary, or nil when docker isn't on this box.
    public static func dockerBinary() -> String? {
        dockerBinaryCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Run `docker <args>` and return trimmed stdout.
    /// nil on any failure: not installed, launch error, timeout, or non-zero
    /// exit. Callers treat nil as "no docker answer", never as empty output.
    public static func dockerRun(_ args: [String], timeout: TimeInterval = 10) -> String? {
        guard let binary = dockerBinary() else { return nil }
        let result = PortManager().runProcess(binary, arguments: args, timeout: timeout)
        guard result.exitStatus == 0, !result.timedOut, !result.outputTruncated else { return nil }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Run `docker <args>` disregarding output; returns whether the command
    /// ran to a zero exit within the timeout. For stop/restart-style calls.
    @discardableResult
    public static func dockerRunQuiet(_ args: [String], timeout: TimeInterval = 30) -> Bool {
        guard let binary = dockerBinary() else { return false }
        let result = PortManager().runProcess(binary, arguments: args, timeout: timeout)
        return result.exitStatus == 0 && !result.timedOut
    }
}
