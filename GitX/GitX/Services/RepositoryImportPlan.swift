import Foundation

/// A plan indexes the existing catalog followed by the new records in insertion order.
/// Resolve paths and read Git metadata off the main actor before mutating the catalog.
struct RepositoryImportPlan: Sendable {
    struct Addition: Sendable {
        let inputIndex: Int
        let path: String
    }

    struct Relationship: Sendable {
        let index: Int
        let parentIndex: Int?
    }

    private(set) var additions: [Addition] = []
    private(set) var relationships: [Relationship] = []
    private(set) var firstIndex: Int?

    init(existing: [SavedRepository], requested: [String]) {
        var paths = existing.map { WorktreePathHelper.canonicalPath($0.path) }
        var indices = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var selected = Set<Int>()
        for (offset, raw) in requested.enumerated() {
            let path = WorktreePathHelper.canonicalPath(raw)
            let index = indices[path] ?? paths.count
            if index == paths.count {
                indices[path] = index
                paths.append(path)
                additions.append(Addition(inputIndex: offset, path: path))
            }
            if firstIndex == nil { firstIndex = index }
            selected.insert(index)
        }

        // A submodule can also have a .git file. Only a shared common directory
        // establishes a relationship, regardless of the checkout's location or name.
        var members: [String: [Int]] = [:]
        var main: [String: Int] = [:]
        var affected = Set<String>()
        for (index, path) in paths.enumerated() {
            guard let gitDir = GitService.resolveGitDirectory(at: path) else { continue }
            let common = GitService.resolveGitCommonDirectory(gitDirectory: gitDir)
            guard FileManager.default.fileExists(atPath: common) else { continue }
            members[common, default: []].append(index)
            if main[common] == nil, WorktreePathHelper.canonicalPath(gitDir) == common {
                main[common] = index
            }
            if selected.contains(index) { affected.insert(common) }
        }

        for common in affected {
            guard let group = members[common] else { continue }
            // Don't import an unselected main checkout. Keep a previously opened
            // representative until the real main checkout joins the catalog.
            let root = main[common]
                ?? group.first { $0 < existing.count && !existing[$0].isLinkedWorktree }
                ?? group.min { paths[$0] < paths[$1] }
            guard let root else { continue }
            for index in group {
                relationships.append(Relationship(index: index, parentIndex: index == root ? nil : root))
            }
        }
    }
}
