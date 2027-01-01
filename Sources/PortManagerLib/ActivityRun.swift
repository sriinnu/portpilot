#if os(macOS)
import Foundation

/// A PID and short command are display labels, never process authority.
struct ActivityLink: Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case tcpPort, udpPort, tcpPeer, udpPeer
        var isPeer: Bool { self == .tcpPeer || self == .udpPeer }
        var transport: String { self == .tcpPort || self == .tcpPeer ? "TCP" : "UDP" }
    }

    struct Process: Hashable, Codable, Sendable {
        let pid: Int
        let name: String
    }

    /// Across runs, group the same label and endpoint even if the numeric PID changed.
    struct Relation: Hashable, Sendable {
        let name: String
        let kind: Kind
        let endpoint: String
    }

    let process: Process
    let kind: Kind
    let endpoint: String
    var relation: Relation { Relation(name: process.name, kind: kind, endpoint: endpoint) }
}

/// A user-supplied reference, never evidence of which process opened a socket.
enum ActivityContext: Codable, Equatable, Sendable {
    case lakshmanaRekha(sessionId: UUID)
    case chitragupta(taskId: String, laneId: String)

    var isValid: Bool {
        switch self {
        case .lakshmanaRekha(let id):
            return id.uuidString != "00000000-0000-0000-0000-000000000000"
        case .chitragupta(let task, let lane):
            return [task, lane].allSatisfy {
                $0.utf8.count <= 128 &&
                    $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.:-]*\z"#, options: .regularExpression) != nil
            }
        }
    }

    /// Only fill the editor. Pasted provenance and extra payloads carry no authority.
    init?(pasted text: String) {
        guard text.utf8.count <= 4_096 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let session = UUID(uuidString: value) {
            self = .lakshmanaRekha(sessionId: session)
        } else {
            guard let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else { return nil }
            if Set(object.keys) == ["taskId", "laneId"],
               let task = object["taskId"] as? String, let lane = object["laneId"] as? String {
                self = .chitragupta(taskId: task, laneId: lane)
            } else {
                let execution: [String: Any]
                if let nested = object["execution"] as? [String: Any] {
                    guard Set(object.keys).isSubset(of: ["execution", "taskId", "laneId", "source"]) else { return nil }
                    execution = nested
                } else {
                    execution = object
                }
                guard Set(execution.keys) == ["task", "lane"],
                      let task = execution["task"] as? [String: String], task.count == 1, let taskID = task["id"],
                      let lane = execution["lane"] as? [String: String], lane.count == 1, let laneID = lane["id"] else { return nil }
                if object["taskId"] != nil || object["laneId"] != nil {
                    guard object["taskId"] as? String == taskID, object["laneId"] as? String == laneID else { return nil }
                }
                self = .chitragupta(taskId: taskID, laneId: laneID)
            }
        }
        guard isValid else { return nil }
    }
}

struct ActivityRun: Codable, Equatable, Identifiable, Sendable {
    enum End: String, Codable, Sendable { case stopped, capacity }
    struct Sample: Codable, Equatable, Sendable {
        let date: Date
        let missed: Bool
        let added: [Int]
        let removed: [Int]
    }

    static let interval: TimeInterval = 15
    static let sampleLimit = 2_880
    static let linkLimit = 8_192
    static let changeLimit = 65_536

    let id: UUID
    let name: String
    let started: Date
    var context: ActivityContext?
    private(set) var ended: Date?
    private(set) var end: End?
    private(set) var links: [ActivityLink] = []
    private(set) var samples: [Sample] = []

    init(name: String, started: Date = Date()) {
        id = UUID()
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        self.started = started
    }

    var successful: Int { samples.lazy.filter { !$0.missed }.count }
    var isLive: Bool { end == nil }
    var coverageGaps: Int {
        var previous = started
        return samples.reduce(0) { count, sample in
            defer { previous = sample.date }
            return count + ((sample.missed || sample.date.timeIntervalSince(previous) > Self.interval * 3) ? 1 : 0)
        }
    }

    private func liveIndices(through index: Int) -> Set<Int> {
        var visible = Set<Int>()
        for sample in samples.prefix(index + 1) {
            visible.subtract(sample.removed)
            visible.formUnion(sample.added)
        }
        return visible
    }

    func map(at index: Int) -> [ActivityLink]? {
        guard samples.indices.contains(index), !samples[index].missed else { return nil }
        return liveIndices(through: index).sorted().map { links[$0] }
    }

    /// Failed observations preserve the last complete set. The next delta spans the gap.
    mutating func record(_ snapshot: Set<ActivityLink>?, at date: Date = Date()) {
        guard isLive else { return }
        let time = max(date, samples.last?.date ?? started)
        if let snapshot {
            guard snapshot.count <= Self.linkLimit else { return stop(at: time, reason: .capacity) }
            let previous = liveIndices(through: samples.count - 1)
            let lookup = Dictionary(uniqueKeysWithValues: links.enumerated().map { ($1, $0) })
            let fresh = snapshot.filter { lookup[$0] == nil }
            let next = Set(snapshot.compactMap { lookup[$0] }).union(links.count..<(links.count + fresh.count))
            let added = next.subtracting(previous)
            let removed = previous.subtracting(next)
            let changes = samples.reduce(0) { $0 + $1.added.count + $1.removed.count }
            guard links.count + fresh.count <= Self.linkLimit,
                  changes + added.count + removed.count <= Self.changeLimit else {
                return stop(at: time, reason: .capacity)
            }
            links.append(contentsOf: fresh)
            samples.append(Sample(date: time, missed: false, added: added.sorted(), removed: removed.sorted()))
        } else {
            samples.append(Sample(date: time, missed: true, added: [], removed: []))
        }
        if samples.count == Self.sampleLimit { stop(at: time, reason: .capacity) }
    }

    mutating func stop(at date: Date = Date(), reason: End = .stopped) {
        guard isLive else { return }
        end = reason
        ended = max(date, samples.last?.date ?? started)
    }

    func difference(from reference: ActivityRun) -> (here: Set<ActivityLink.Relation>, there: Set<ActivityLink.Relation>)? {
        guard successful > 0, reference.successful > 0 else { return nil }
        let a = Set(links.map(\.relation)), b = Set(reference.links.map(\.relation))
        return (a.subtracting(b), b.subtracting(a))
    }

    /// Validate every saved index before replaying a file from disk.
    func validForArchive() -> Bool {
        guard let ended, end != nil, successful > 0, name.count <= 64, context?.isValid != false,
              samples.count <= Self.sampleLimit, links.count <= Self.linkLimit, Set(links).count == links.count,
              links.allSatisfy({ $0.process.pid > 0 && !$0.process.name.isEmpty && $0.process.name.utf8.count <= 256
                  && !$0.endpoint.isEmpty && $0.endpoint.utf8.count <= 128 }) else { return false }
        var seen = Set<Int>(), active = Set<Int>()
        var previous = started
        var total = 0
        for sample in samples {
            total += sample.added.count + sample.removed.count
            guard total <= Self.changeLimit, sample.date >= previous, sample.date <= ended,
                  !sample.missed || (sample.added.isEmpty && sample.removed.isEmpty) else { return false }
            previous = sample.date
            for index in sample.removed where active.remove(index) == nil { return false }
            for index in sample.added {
                guard links.indices.contains(index), active.insert(index).inserted else { return false }
                seen.insert(index)
            }
        }
        return seen.count == links.count
    }
}
#endif
