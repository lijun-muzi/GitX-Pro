import Foundation

struct RepositoryGroup: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var isExpanded: Bool
    var sortOrder: Int

    init(id: UUID = UUID(), name: String, isExpanded: Bool = true, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.sortOrder = sortOrder
    }
}

struct SavedRepository: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var path: String
    var groupId: UUID?
    var accentIndex: Int
    var addedAt: Date
    var isPinned: Bool
    var iconFileName: String?
    var parentRepositoryId: UUID? = nil

    var isLinkedWorktree: Bool { parentRepositoryId != nil }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case path
        case groupId
        case accentIndex
        case addedAt
        case isPinned
        case iconFileName
        case parentRepositoryId
    }

    init(
        id: UUID = UUID(),
        name: String,
        path: String,
        groupId: UUID? = nil,
        accentIndex: Int? = nil,
        addedAt: Date = Date(),
        isPinned: Bool = false,
        iconFileName: String? = nil,
        parentRepositoryId: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.groupId = groupId
        self.accentIndex = accentIndex ?? Self.stableAccentIndex(for: name)
        self.addedAt = addedAt
        self.isPinned = isPinned
        self.iconFileName = iconFileName
        self.parentRepositoryId = parentRepositoryId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let decodedName = try container.decode(String.self, forKey: .name)
        self.name = decodedName
        self.path = try container.decode(String.self, forKey: .path)
        self.groupId = try container.decodeIfPresent(UUID.self, forKey: .groupId)
        self.accentIndex = try container.decodeIfPresent(Int.self, forKey: .accentIndex) ?? Self.stableAccentIndex(for: decodedName)
        self.addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.iconFileName = try container.decodeIfPresent(String.self, forKey: .iconFileName)
        self.parentRepositoryId = try container.decodeIfPresent(UUID.self, forKey: .parentRepositoryId)
    }

    static func stableAccentIndex(for seed: String) -> Int {
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(hash % 8)
    }

    var abbreviatedPath: String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

struct RepositoryStatusSummary: Equatable, Sendable {
    var currentBranch: String
    var upstream: String?
    var stagedCount: Int
    var unstagedCount: Int
    var untrackedCount: Int
    var conflictedCount: Int
    var aheadCount: Int
    var behindCount: Int
    var isMissing: Bool
    var isDetachedHead: Bool
    var lastCommitHash: String?
    var lastCommitSubject: String?
    var lastCommitDate: Date?
    var remoteURL: String?

    init(
        currentBranch: String = "main",
        upstream: String? = nil,
        stagedCount: Int = 0,
        unstagedCount: Int = 0,
        untrackedCount: Int = 0,
        conflictedCount: Int = 0,
        aheadCount: Int = 0,
        behindCount: Int = 0,
        isMissing: Bool = false,
        isDetachedHead: Bool = false,
        lastCommitHash: String? = nil,
        lastCommitSubject: String? = nil,
        lastCommitDate: Date? = nil,
        remoteURL: String? = nil
    ) {
        self.currentBranch = currentBranch
        self.upstream = upstream
        self.stagedCount = stagedCount
        self.unstagedCount = unstagedCount
        self.untrackedCount = untrackedCount
        self.conflictedCount = conflictedCount
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.isMissing = isMissing
        self.isDetachedHead = isDetachedHead
        self.lastCommitHash = lastCommitHash
        self.lastCommitSubject = lastCommitSubject
        self.lastCommitDate = lastCommitDate
        self.remoteURL = remoteURL
    }

    var totalDirtyCount: Int {
        stagedCount + unstagedCount + untrackedCount + conflictedCount
    }

    var hasUnpushed: Bool {
        aheadCount > 0
    }

    var isClean: Bool {
        !isMissing && totalDirtyCount == 0
    }

    static let missing = RepositoryStatusSummary(
        currentBranch: "—",
        isMissing: true
    )
}

/// All dashboard badges describe the same unfiltered top-level catalog.
struct RepositoryOverview {
    private(set) var total = 0
    private(set) var dirty = 0
    private(set) var unpushed = 0
    private(set) var unpushedCommits = 0
    private(set) var missing = 0
    private(set) var visible: [SavedRepository] = []

    init(repositories: [SavedRepository], summaries: [UUID: RepositoryStatusSummary], filter: RepoFilter, search: String) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for repo in repositories where !repo.isLinkedWorktree {
            let status = summaries[repo.id]
            let isMissing = status?.isMissing == true
            let isDirty = !isMissing && (status?.totalDirtyCount ?? 0) > 0
            let hasUnpushed = !isMissing && status?.hasUnpushed == true
            total += 1
            if isDirty { dirty += 1 }
            if hasUnpushed, let status {
                unpushed += 1
                unpushedCommits += status.aheadCount
            }
            if isMissing { missing += 1 }
            switch filter {
            case .dirty where !isDirty, .unpushed where !hasUnpushed, .missing where !isMissing:
                continue
            default:
                break
            }
            if query.isEmpty || repo.name.lowercased().contains(query) || repo.path.lowercased().contains(query) {
                visible.append(repo)
            }
        }
    }

    func count(for filter: RepoFilter) -> Int {
        switch filter {
        case .all: return total
        case .dirty: return dirty
        case .unpushed: return unpushed
        case .missing: return missing
        }
    }
}

enum RepoFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case dirty = "有改动"
    case unpushed = "待推送"
    case missing = "失效"

    var id: String { rawValue }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .all: return lang.t("全部", "All")
        case .dirty: return lang.t("有改动", "Modified")
        case .unpushed: return lang.t("待推送", "Unpushed")
        case .missing: return lang.t("失效", "Missing")
        }
    }
}

enum NavigationDestination: Hashable, Sendable {
    case dashboard
    case globalStats
    case repository(UUID)
}
