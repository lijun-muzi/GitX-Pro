import Foundation

/// Full, unfiltered lists for one workspace snapshot. Building and sorting the
/// directory trees does not require the main actor or the current search term.
struct WorkspaceFileLists: Sendable {
    let staged: [GitFileChange]
    let unstaged: [GitFileChange]
    let stagedTree: [FlatFileTreeRow]
    let unstagedTree: [FlatFileTreeRow]
    let sections: [ChangeListSection]
    let unversioned: [GitFileChange]
    let unversionedTree: [FlatFileTreeRow]

    /// nil means list view. An empty set means a fully expanded tree.
    init(changes: [GitFileChange], state: RepoChangeListState, collapsed: Set<String>?,
         reusingStaging previous: WorkspaceFileLists? = nil) {
        func rows(_ files: [GitFileChange], _ scope: String, staged: Bool = false) -> [FlatFileTreeRow] {
            guard let collapsed, !files.isEmpty else { return [] }
            return FlatFileTreeRow.flatten(changes: files, staged: staged,
                                           collapsedDirectories: collapsed, scopeKey: scope)
        }
        staged = previous?.staged ?? changes.filter { $0.isStaged && !$0.isConflicted }
        unstaged = previous?.unstaged ?? changes.filter { $0.isUnstaged || $0.isUntracked || $0.isConflicted }
        stagedTree = previous?.stagedTree ?? rows(staged, "staged", staged: true)
        unstagedTree = previous?.unstagedTree ?? rows(unstaged, "unstaged")
        let byPath = Dictionary(changes.lazy.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        sections = state.lists.map { list in
            let files = list.filePaths.compactMap { byPath[$0] }
            let tree = rows(files, "cl:\(list.id.uuidString)")
            return ChangeListSection(list: list, files: files, allActiveFiles: files,
                                     treeRows: tree, allTreeRows: tree,
                                     rememberedCleanCount: list.isExcludedFromCommit ? list.filePaths.count - files.count : 0)
        }
        unversioned = ChangeListReconciler.unversionedChanges(state: state, currentChanges: changes)
        unversionedTree = rows(unversioned, "unversioned")
    }
}

/// Filtering must narrow directory actions to the matching files, including
/// descendants of a collapsed folder that have no visible file row.
struct WorkspaceFileFilter {
    private let matches: Set<String>?

    init(_ query: String, changes: [GitFileChange]) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { matches = nil; return }
        let paths = Set(changes.lazy.map(\.path).filter { $0.lowercased().contains(term) })
        matches = paths.count == changes.count ? nil : paths
    }

    func files(_ all: [GitFileChange]) -> [GitFileChange] {
        guard let matches else { return all }
        return all.filter { matches.contains($0.path) }
    }

    func rows(_ all: [FlatFileTreeRow]) -> [FlatFileTreeRow] {
        guard let matches else { return all }
        return all.compactMap { row in
            // Git keeps a trailing slash on untracked directories, unlike the display tree.
            if !row.isDirectory { return matches.contains(row.change?.path ?? row.fullPath) ? row : nil }
            let paths = row.descendantFilePaths.filter { matches.contains($0) }
            guard !paths.isEmpty else { return nil }
            return FlatFileTreeRow(id: row.id, name: row.name, fullPath: row.fullPath,
                                   collapseKey: row.collapseKey, depth: row.depth, isDirectory: true,
                                   isCollapsed: row.isCollapsed, descendantFilePaths: paths, change: nil)
        }
    }

    func sections(_ all: [ChangeListSection]) -> [ChangeListSection] {
        guard matches != nil else { return all }
        return all.map { section in
            ChangeListSection(list: section.list, files: files(section.allActiveFiles),
                              allActiveFiles: section.allActiveFiles, treeRows: rows(section.allTreeRows),
                              allTreeRows: section.allTreeRows, rememberedCleanCount: section.rememberedCleanCount)
        }
    }
}
