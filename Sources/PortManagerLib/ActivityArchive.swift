#if os(macOS)
import Foundation

/// Only explicitly saved, finished runs go to disk. Readers see either the old or the new file.
public struct ActivityArchive: Sendable {
    enum Failure: LocalizedError {
        case invalid, full, unknown, unavailable, conflict, invalidContext, unlinked
        var errorDescription: String? {
            switch self {
            case .invalid: return "Couldn't verify the saved activity file. It was left untouched."
            case .full: return "Activity storage is full. Delete a saved run to make room."
            case .unknown: return "Choose an existing run and a different reference run."
            case .unavailable: return "Finish the run with at least one successful sample first."
            case .conflict: return "The saved run changed. Reopen Activity to refresh it."
            case .invalidContext: return "Check the session ID or the task and lane IDs."
            case .unlinked: return "This run has no linked session. Link it in PortPilot first."
            }
        }
    }

    private struct Storage: Codable {
        let version: Int
        let runs: [ActivityRun]

        // Older clients must not silently strip links on their next write.
        static func version(for runs: [ActivityRun]) -> Int {
            runs.contains(where: { $0.context != nil }) ? 2 : 1
        }
    }

    static let maxRuns = 6
    private static let maxBytes = 12 * 1_024 * 1_024
    private let file: PrivateArchiveFile

    public init(directory: URL? = nil) {
        file = PrivateArchiveFile("activity-runs", directory: directory, maxBytes: Self.maxBytes)
    }

    func load() throws -> [ActivityRun] {
        let contents: Data?
        do { contents = try file.read() } catch { throw Failure.invalid }
        guard let data = contents else { return [] }
        guard let storage = try? JSONDecoder().decode(Storage.self, from: data),
              storage.runs.count <= Self.maxRuns, storage.version == Storage.version(for: storage.runs),
              Set(storage.runs.map(\.id)).count == storage.runs.count,
              storage.runs.allSatisfy({ $0.validForArchive() }) else { throw Failure.invalid }
        return storage.runs
    }

    func save(_ run: ActivityRun) throws {
        guard run.validForArchive(), run.context == nil else { throw Failure.unavailable }
        try change { runs in
            guard !runs.contains(where: { $0.id == run.id }) else { throw Failure.unknown }
            runs.insert(run, at: 0)
        }
    }

    func setContext(_ value: ActivityContext?, for expected: ActivityRun) throws {
        guard value?.isValid != false, (value == nil) != (expected.context == nil) else {
            throw Failure.invalidContext
        }
        try change { runs in
            guard let index = runs.firstIndex(of: expected) else { throw Failure.conflict }
            runs[index].context = value
        }
    }

    func delete(_ expected: ActivityRun) throws {
        try change { runs in
            guard let index = runs.firstIndex(of: expected) else { throw Failure.conflict }
            runs.remove(at: index)
        }
    }

    private func change(_ update: (inout [ActivityRun]) throws -> Void) throws {
        try file.replace {
            var runs = try load()
            try update(&runs)
            guard runs.count <= Self.maxRuns else { throw Failure.full }
            let data = try JSONEncoder().encode(Storage(version: Storage.version(for: runs), runs: runs))
            guard data.count <= Self.maxBytes else { throw Failure.full }
            return data
        }
    }

    public func summary(run id: UUID? = nil, comparing reference: UUID? = nil) throws -> String {
        let runs = try load()
        guard let id else {
            guard reference == nil else { throw Failure.unknown }
            return try ActivityReport(runs: runs).json()
        }
        guard let run = runs.first(where: { $0.id == id }) else { throw Failure.unknown }
        guard let reference else { return try ActivityReport(runs: [run]).json() }
        guard let other = runs.first(where: { $0.id == reference }), id != reference else { throw Failure.unknown }
        return try ActivityReport(runs: [run, other], compare: true).json()
    }

    public func linkedSummary(run id: UUID) throws -> String {
        try linkedSummary(run: id, matching: nil)
    }

    func linkedSummary(run id: UUID, matching expected: ActivityRun?) throws -> String {
        struct LinkedReport: Encodable {
            let schema = "portpilot.activity.link.v1"
            let association = "user_supplied"
            let context: ActivityContext
            let report: ActivityReport
        }
        guard let run = try load().first(where: { $0.id == id }) else { throw Failure.unknown }
        if let expected, run != expected { throw Failure.conflict }
        guard let context = run.context else { throw Failure.unlinked }
        return try activityJSON(LinkedReport(context: context, report: ActivityReport(runs: [run])))
    }
}

/// A positive list of aggregate fields. Never serialize the archive or user-supplied strings to a consumer.
struct ActivityReport: Encodable {
    struct Summary: Encodable {
        let runId: UUID
        let startedAt: Date
        let endedAt: Date
        let stopReason: ActivityRun.End
        let successfulSamples: Int
        let missedSamples: Int
        let gaps: Int
        let processLabels: Int
        let portRelations: Int
        let peerRelations: Int
    }
    struct Comparison: Encodable {
        let onlyInRun: Int
        let onlyInReference: Int
    }
    let schema = "portpilot.activity.v1"
    let scope = "visible_mac_sockets"
    let sampleIntervalSeconds = Int(ActivityRun.interval)
    let runs: [Summary]
    let comparison: Comparison?

    init(runs: [ActivityRun], compare: Bool = false) throws {
        self.runs = try runs.map { run in
            guard let ended = run.ended, let reason = run.end, run.successful > 0 else { throw ActivityArchive.Failure.unavailable }
            let relations = Set(run.links.map(\.relation))
            let peers = relations.lazy.filter(\.kind.isPeer).count
            return Summary(runId: run.id, startedAt: run.started, endedAt: ended, stopReason: reason,
                           successfulSamples: run.successful, missedSamples: run.samples.count - run.successful,
                           gaps: run.coverageGaps, processLabels: Set(relations.map(\.name)).count,
                           portRelations: relations.count - peers, peerRelations: peers)
        }
        if compare {
            guard runs.count == 2, runs[0].id != runs[1].id, let diff = runs[0].difference(from: runs[1]) else {
                throw ActivityArchive.Failure.unknown
            }
            comparison = Comparison(onlyInRun: diff.here.count, onlyInReference: diff.there.count)
        } else {
            comparison = nil
        }
    }

    func json() throws -> String { try activityJSON(self) }
}

private func activityJSON(_ report: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding: try encoder.encode(report), as: UTF8.self)
}
#endif
