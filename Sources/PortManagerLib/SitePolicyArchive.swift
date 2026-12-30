#if os(macOS)
import Foundation

extension SitePolicy {
    enum InputError: LocalizedError {
        case empty, tooLarge, invalid(String, Int), duplicate(String, Int)

        var errorDescription: String? {
            switch self {
            case .empty: return "Enter at least one hostname."
            case .tooLarge: return "Use up to \(SiteFirewall.limit) names and 32 KiB of text."
            case .invalid(let column, let line): return "Check \(column) on line \(line). Enter just the hostname."
            case .duplicate(let column, let line): return "Duplicate in \(column) on line \(line). Use each name only once."
            }
        }
    }

    static func parse(mode: Mode, exact: String, includingChildren: String) throws -> Self {
        guard exact.utf8.count + includingChildren.utf8.count <= 32_768 else { throw InputError.tooLarge }
        var result = Self(mode: mode)
        var seen = Set<String>()
        for (text, column, subtree) in [(exact, "Exact hosts", false), (includingChildren, "Include subdomains", true)] {
            for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                let raw = line.trimmingCharacters(in: .whitespaces)
                guard !raw.isEmpty else { continue }
                guard let host = SiteFirewall.hostname(raw) else { throw InputError.invalid(column, index + 1) }
                guard seen.insert(host).inserted else { throw InputError.duplicate(column, index + 1) }
                guard seen.count <= SiteFirewall.limit else { throw InputError.tooLarge }
                result.rules.append(.init(host: host, subdomains: subtree))
            }
        }
        guard !result.rules.isEmpty else { throw InputError.empty }
        return result
    }
}

struct SiteProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let policy: SitePolicy

    var valid: Bool {
        (1...64).contains(name.utf8.count) &&
        name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) && policy.valid
    }
}

struct SitePolicyArchive: Sendable {
    enum Failure: LocalizedError {
        case invalid, duplicate, full, conflict
        var errorDescription: String? {
            switch self {
            case .invalid: return "Couldn't verify the policy names, rules or file permissions. No changes made."
            case .duplicate: return "A profile with that name already exists. Choose a new name."
            case .full: return "Delete a saved profile to make room."
            case .conflict: return "The selected profile changed. Reopen Profiles to review it."
            }
        }
    }

    private struct Storage: Codable {
        let version: Int
        let profiles: [SiteProfile]
    }

    static let limit = 16
    private let file: PrivateArchiveFile

    init(directory: URL? = nil) {
        file = PrivateArchiveFile("site-policies", directory: directory, maxBytes: 512 * 1_024)
    }

    func load() throws -> [SiteProfile] {
        do {
            guard let data = try file.read() else { return [] }
            let storage = try JSONDecoder().decode(Storage.self, from: data)
            let profiles = storage.profiles
            guard storage.version == 1, profiles.count <= Self.limit, profiles.allSatisfy(\.valid),
                  Set(profiles.map(\.id)).count == profiles.count,
                  Set(profiles.map { $0.name.lowercased() }).count == profiles.count else { throw Failure.invalid }
            return profiles
        } catch { throw Failure.invalid }
    }

    @discardableResult
    func save(_ policy: SitePolicy, name: String, replacing original: SiteProfile? = nil) throws -> SiteProfile {
        let item = SiteProfile(id: original?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), policy: policy)
        guard item.valid else { throw Failure.invalid }
        try change { profiles in
            if let original {
                guard let index = profiles.firstIndex(of: original) else { throw Failure.conflict }
                profiles.remove(at: index)
            }
            guard profiles.count < Self.limit else { throw Failure.full }
            guard !profiles.contains(where: { $0.name.lowercased() == item.name.lowercased() }) else {
                throw Failure.duplicate
            }
            profiles.insert(item, at: 0)
        }
        return item
    }

    func delete(_ expected: SiteProfile) throws {
        try change { profiles in
            guard let index = profiles.firstIndex(of: expected) else { throw Failure.conflict }
            profiles.remove(at: index)
        }
    }

    private func change(_ update: (inout [SiteProfile]) throws -> Void) throws {
        try file.replace {
            var profiles = try load()
            try update(&profiles)
            return try JSONEncoder().encode(Storage(version: 1, profiles: profiles))
        }
    }
}
#endif
