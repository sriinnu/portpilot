import Foundation
import Combine

@MainActor
final class ActivityRunStore: ObservableObject {
    @Published private(set) var runs: [ActivityRun] = []
    @Published private(set) var saved = Set<UUID>()
    @Published private(set) var busy = false
    @Published var issue: String?
    private let archive: ActivityArchive
    private var polling: Task<Void, Never>?

    init(archive: ActivityArchive = ActivityArchive()) { self.archive = archive }

    var live: ActivityRun? { runs.first(where: \.isLive) }

    deinit { polling?.cancel() }

    func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let history = try await Task.detached(priority: .utility) { [archive] in try archive.load() }.value
            runs = runs.filter { !saved.contains($0.id) } + history
            saved = Set(history.map(\.id))
        } catch { issue = error.localizedDescription }
    }

    func start(_ name: String) -> UUID? {
        guard live == nil else { return nil }
        guard runs.count - saved.count < ActivityArchive.maxRuns else {
            issue = "Save or discard a temporary run before starting another."
            return nil
        }

        let run = ActivityRun(name: name)
        runs.insert(run, at: 0)
        polling = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .utility) { try? ActivitySampler.sample() }.value
                guard !Task.isCancelled, self?.live?.id == run.id,
                      let index = self?.runs.firstIndex(where: { $0.id == run.id }) else { return }
                self?.runs[index].record(snapshot)
                guard self?.live?.id == run.id else { return }
                try? await Task.sleep(nanoseconds: UInt64(ActivityRun.interval) * 1_000_000_000)
            }
        }
        return run.id
    }

    func stop() {
        polling?.cancel()
        polling = nil
        if let index = runs.firstIndex(where: \.isLive) { runs[index].stop() }
    }

    func save(_ run: ActivityRun) async {
        guard !busy, !run.isLive, !saved.contains(run.id) else { return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .utility) { [archive] in try archive.save(run) }.value
            saved.insert(run.id)
        } catch { issue = error.localizedDescription }
    }

    func setContext(_ value: ActivityContext?, for run: ActivityRun) async {
        guard !busy, saved.contains(run.id) else { return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .utility) { [archive] in
                try archive.setContext(value, for: run)
            }.value
            if let index = runs.firstIndex(of: run) { runs[index].context = value }
        } catch { issue = error.localizedDescription }
    }

    func linkedSummary(for run: ActivityRun) async throws -> String {
        guard !busy, saved.contains(run.id) else { throw ActivityArchive.Failure.conflict }
        busy = true
        defer { busy = false }
        return try await Task.detached(priority: .utility) { [archive] in
            try archive.linkedSummary(run: run.id, matching: run)
        }.value
    }

    func remove(_ run: ActivityRun) async {
        guard !busy, !run.isLive else { return }
        busy = true
        defer { busy = false }
        do {
            if saved.contains(run.id) {
                try await Task.detached(priority: .utility) { [archive] in try archive.delete(run) }.value
                saved.remove(run.id)
            }
            runs.removeAll { $0.id == run.id }
        } catch { issue = error.localizedDescription }
    }
}
