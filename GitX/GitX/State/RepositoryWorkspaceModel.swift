import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum WorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case changes = "文件状态"
    case history = "提交历史"
    case branches = "分支贮藏"
    case stats = "仓库统计"

    var id: String { rawValue }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .changes: return lang.t("文件状态", "Changes")
        case .history: return lang.t("提交历史", "History")
        case .branches: return lang.t("分支贮藏", "Branches")
        case .stats: return lang.t("仓库统计", "Stats")
        }
    }
}

enum BranchesSubTab: String, CaseIterable, Identifiable, Sendable {
    case branches = "分支"
    case stashes = "贮藏"
    case tags = "标签"
    case worktrees = "工作树"
    case remotes = "远端"

    var id: String { rawValue }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .branches: return lang.t("分支", "Branches")
        case .stashes: return lang.t("贮藏", "Stashes")
        case .tags: return lang.t("标签", "Tags")
        case .worktrees: return lang.t("工作树", "Worktrees")
        case .remotes: return lang.t("远端", "Remotes")
        }
    }
}

struct FlatFileTreeRow: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let fullPath: String
    let collapseKey: String
    let depth: Int
    let isDirectory: Bool
    let isCollapsed: Bool
    let descendantFilePaths: [String]
    let change: GitFileChange?

    static func flatten(
        changes: [GitFileChange],
        staged: Bool,
        collapsedDirectories: Set<String> = [],
        scopeKey: String = ""
    ) -> [FlatFileTreeRow] {
        let tree = FileTreeNode.buildTree(from: changes, staged: staged)
        var result: [FlatFileTreeRow] = []
        result.reserveCapacity(changes.count + 8)

        func collectDescendants(_ node: FileTreeNode) -> [String] {
            if !node.isDirectory {
                return node.change.map { [$0.path] } ?? []
            }
            var paths: [String] = []
            for child in node.children {
                paths.append(contentsOf: collectDescendants(child))
            }
            return paths
        }

        func walk(_ nodes: [FileTreeNode], depth: Int) {
            for node in nodes {
                let collapseKey = scopeKey.isEmpty ? node.fullPath : "\(scopeKey)::\(node.fullPath)"
                let isCollapsed = node.isDirectory && collapsedDirectories.contains(collapseKey)
                let descendants = node.isDirectory ? collectDescendants(node) : (node.change.map { [$0.path] } ?? [])
                result.append(FlatFileTreeRow(
                    id: node.id,
                    name: node.name,
                    fullPath: node.fullPath,
                    collapseKey: collapseKey,
                    depth: depth,
                    isDirectory: node.isDirectory,
                    isCollapsed: isCollapsed,
                    descendantFilePaths: descendants,
                    change: node.change
                ))
                if node.isDirectory && !isCollapsed && !node.children.isEmpty {
                    walk(node.children, depth: depth + 1)
                }
            }
        }
        walk(tree, depth: 0)
        return result
    }
}

@Observable
@MainActor
final class RepositoryWorkspaceModel {
    var repository: SavedRepository

    var selectedTab: WorkspaceTab = .history
    var branchesSubTab: BranchesSubTab = .branches
    var statusSummary: RepositoryStatusSummary = .init()
    var isBusy: Bool = false
    var busyMessage: String = ""
    var errorMessage: String?

    // Changes & Diff (cached derived lists so typing in composer doesn't re-filter or rebuild trees)
    var changes: [GitFileChange] = [] {
        didSet { rebuildFilteredFileLists() }
    }
    var fileFilterText: String = "" {
        didSet { rebuildFilteredFileLists() }
    }
    var useTreeView: Bool {
        appStore?.settings.useChangesTreeView ?? false
    }
    var collapsedTreeDirectories: Set<String> = [] {
        didSet { rebuildTreeLists() }
    }
    private(set) var stagedFiles: [GitFileChange] = []
    private(set) var unstagedFiles: [GitFileChange] = []
    private(set) var stagedTreeRows: [FlatFileTreeRow] = []
    private(set) var unstagedTreeRows: [FlatFileTreeRow] = []
    private(set) var allStagedTreeRows: [FlatFileTreeRow] = []
    private(set) var allUnstagedTreeRows: [FlatFileTreeRow] = []
    private(set) var hasStagedChanges: Bool = false

    // Changelists (file-level IDEA-style grouping)
    var changeListState: RepoChangeListState = .initialDefault()
    private(set) var changeListSections: [ChangeListSection] = []
    private(set) var allUnversionedFiles: [GitFileChange] = []
    private(set) var unversionedFiles: [GitFileChange] = []
    private(set) var unversionedTreeRows: [FlatFileTreeRow] = []
    private(set) var allUnversionedTreeRows: [FlatFileTreeRow] = []
    var isUnversionedCollapsed: Bool = false
    var selectedCommitPaths: Set<String> = []
    private var manuallyUncheckedPaths: Set<String> = []
    private var knownActiveChangePaths: Set<String> = []

    var selectedFile: GitFileChange?
    var selectedFileIsStaged: Bool = false

    private struct DiffTarget: Equatable {
        let path: String
        let head: String?
        let file: GitFileChange
        let staged: Bool
        let mode: ChangesViewMode
    }

    private var selectedDiffTarget: DiffTarget? {
        guard let file = selectedFile, !file.isConflicted, !statusSummary.isMissing else { return nil }
        return DiffTarget(path: repository.path, head: statusSummary.lastCommitHash,
                          file: file, staged: selectedFileIsStaged, mode: changesViewMode)
    }

    private var diffTarget: DiffTarget?
    private var diffFiles: [DiffFile] = []
    var activeDiffFiles: [DiffFile] { diffTarget == selectedDiffTarget ? diffFiles : [] }
    // Leave the native table mounted while refreshing the same preview.
    var isLoadingDiff: Bool { activeDiffFiles.isEmpty && diffLoadTask != nil }

    // Conflict Resolution & In-Progress Operation
    var operationInProgress: GitOperationInProgress? = nil
    var activeConflictFile: ParsedConflictFile? = nil
    var isLoadingConflict: Bool = false

    var conflictedFiles: [GitFileChange] { changes.filter(\.isConflicted) }
    var hasConflicts: Bool { !conflictedFiles.isEmpty }
    var hasActiveOperationOrConflicts: Bool { operationInProgress != nil || hasConflicts }

    // Commit Composer
    var commitSummary: String = ""
    var commitBody: String = ""
    var commitComposerFocusToken: Int = 0
    var isAmend: Bool = false
    var pushAfterCommit: Bool = false
    var isGeneratingAI: Bool = false
    private var draftMessagesByChangeList: [UUID: (summary: String, body: String)] = [:]
    private var activeDraftChangeListId: UUID? = nil

    // History & Graph
    var commits: [GitCommit] = []
    var graphRows: [CommitGraphRow] = []
    var maxLanesOverall: Int = 2
    var historyAllBranches: Bool = true
    var historyIncludeRemotes: Bool = true
    var historyTopoOrder: Bool = true
    var historySearch = HistorySearch() {
        didSet {
            if oldValue.normalized != historyFilter { historyRequest?.cancel() }
        }
    }
    private(set) var loadedHistoryFilter = HistorySearch()
    private var nextHistoryOffset: Int?
    @ObservationIgnored private var historyRequest: Task<GitService.HistoryPage, Error>?
    @ObservationIgnored private var historyGeneration = 0

    var historyFilter: HistorySearch { historySearch.normalized }
    var historySearchPending: Bool { loadedHistoryFilter != historyFilter }
    var isSelectingUncommittedInHistory: Bool = false
    var selectedCommit: GitCommit?
    var selectedCommitFiles: [CommitFileStat] = []
    var selectedCommitFilePath: String?
    var selectedCommitDiffFiles: [DiffFile] = []
    private(set) var isLoadingCommitDiff = false
    private(set) var commitDiffError: String?
    var isLoadingHistory: Bool = false
    var hasMoreCommits: Bool = true
    private var historyLoadedOnce: Bool = false
    private var hasLoadedInitial: Bool = false

    // Branches / Stashes / Tags / Worktrees / Remotes
    var branches: [GitBranch] = []
    var tags: [GitTag] = []
    var stashes: [GitStash] = []
    var remotes: [GitRemote] = []
    var worktrees: [GitWorktree] = []
    var selectedStash: GitStash?
    var selectedStashDiffFiles: [DiffFile] = []
    @ObservationIgnored private var metaLoadedOnce = false
    @ObservationIgnored private var metadataRequest: Task<Void, Never>?
    @ObservationIgnored private var initialRequest: Task<Void, Never>?

    // Single-repo Stats
    var repoStats: StatsSnapshot?
    private var statsRequest: Task<Void, Never>?
    var isLoadingStats: Bool { statsRequest != nil }

    // Sheets
    var showCreateBranchSheet: Bool = false
    var branchStartPoint: String?
    var pendingBranchDeletion: BranchDeletionPlan?
    private var preparingBranchDeletion = false
    var showSaveStashSheet: Bool = false
    var showCreateTagSheet: Bool = false
    var tagTargetHash: String?
    var showRepoSettingsSheet: Bool = false
    var showCreateChangeListSheet: Bool = false
    var editingChangeList: ChangeList? = nil
    var moveAfterCreatePaths: [String] = []
    var showCreateWorktreeSheet: Bool = false
    var worktreeStartPoint: String? = nil
    var worktreePresetBranch: GitBranch? = nil
    var pendingRemoveWorktree: GitWorktree? = nil
    var pendingLockWorktree: GitWorktree? = nil

    var currentWorktree: GitWorktree? { worktrees.first(where: \.isCurrent) }
    var mainWorktree: GitWorktree? { worktrees.first(where: \.isMain) }
    var isLinkedWorktree: Bool { currentWorktree.map { !$0.isMain } ?? repository.isLinkedWorktree }
    var prunableWorktreesCount: Int { worktrees.filter(\.isPrunable).count }
    var worktreeByBranch: [String: GitWorktree] {
        var map: [String: GitWorktree] = [:]
        for wt in worktrees {
            if let branch = wt.branch, !branch.isEmpty, map[branch] == nil {
                map[branch] = wt
            }
        }
        return map
    }

    private var watcher: DirectoryWatcher?
    private weak var appStore: AppStore?
    private var diffLoadTask: Task<Void, Never>?
    private var conflictLoadTask: Task<Void, Never>?
    private var commitSelectTask: Task<Void, Never>?
    private var commitFileDiffTask: Task<Void, Never>?
    private var worktreeStatusTask: Task<Void, Never>?
    @ObservationIgnored private var lastWorktreeRead: ContinuousClock.Instant?
    private var lastKnownRefsFingerprint: String?
    private var lastAutoSyncAt: Date = .distantPast
    private var pendingWatcherKinds: DirectoryChangeKind = []
    private var isAutoSyncing: Bool = false

    init(repository: SavedRepository, appStore: AppStore) {
        self.repository = repository
        self.appStore = appStore
        self.changeListState = appStore.loadChangeListState(for: repository.id)
        if let existing = appStore.statusSummaries[repository.id] {
            self.statusSummary = existing
        }
    }

    func startWatchingIfNeeded() {
        guard appStore?.settings.autoRefreshEnabled == true else { return }
        guard watcher == nil, GitService.isGitRepository(at: repository.path) else { return }
        let gitDirPath = GitService.resolveGitDirectory(at: repository.path)
        let gitCommonDirPath = GitService.resolveGitCommonDirectory(at: repository.path)
        watcher = DirectoryWatcher(
            path: repository.path,
            gitDirPath: gitDirPath,
            gitCommonDirPath: gitCommonDirPath
        ) { [weak self] kinds in
            Task { @MainActor [weak self] in
                await self?.handleWatcherEvent(kinds)
            }
        }
    }

    private func handleWatcherEvent(_ kinds: DirectoryChangeKind) async {
        pendingWatcherKinds.formUnion(kinds)
        guard !isBusy, !isAutoSyncing else { return }
        await drainPendingWatcherEvents()
    }

    private func drainPendingWatcherEvents() async {
        guard !isBusy, !isAutoSyncing, !pendingWatcherKinds.isEmpty else { return }
        isAutoSyncing = true
        defer { isAutoSyncing = false }

        while !pendingWatcherKinds.isEmpty && !isBusy {
            let kinds = pendingWatcherKinds
            pendingWatcherKinds = []
            await performExternalSync(includeGitMetadata: kinds.contains(.gitMetadata))
        }
    }

    /// Lightweight freshness check used when returning to the app or switching back to an open tab.
    func syncIfStale(force: Bool = false, cooldown: TimeInterval = 1.5) async {
        guard hasLoadedInitial, !isBusy, !isAutoSyncing else { return }
        if !force && Date().timeIntervalSince(lastAutoSyncAt) < cooldown {
            return
        }
        isAutoSyncing = true
        defer { isAutoSyncing = false }

        await performExternalSync(includeGitMetadata: true)

        if !pendingWatcherKinds.isEmpty && !isBusy {
            let remaining = pendingWatcherKinds
            pendingWatcherKinds = []
            await performExternalSync(includeGitMetadata: remaining.contains(.gitMetadata))
        }
    }

    private func performExternalSync(includeGitMetadata: Bool) async {
        lastAutoSyncAt = Date()
        await refreshStatusAndChanges()
        guard !Task.isCancelled, !statusSummary.isMissing else { return }

        let headChanged = statusSummary.lastCommitHash != nil && statusSummary.lastCommitHash != commits.first?.hash
        guard includeGitMetadata || headChanged else { return }

        let newFingerprint = await GitService.refsFingerprint(
            at: repository.path,
            currentBranch: statusSummary.currentBranch
        )
        guard !Task.isCancelled else { return }
        guard newFingerprint != lastKnownRefsFingerprint else {
            // A worktree lock changes Git metadata without changing any refs.
            if includeGitMetadata && worktrees.count > 1 {
                try? await refreshWorktreeList()
            }
            return
        }
        lastKnownRefsFingerprint = newFingerprint

        if historyLoadedOnce || selectedTab == .history {
            await loadHistory(reset: true, preserveSelection: true)
        }
        await loadBranchesAndMeta(force: true)
    }

    func stopFileWatcher() {
        watcher?.stop()
        watcher = nil
        pendingWatcherKinds = []
    }

    func stopWatching() {
        stopFileWatcher()
        initialRequest?.cancel()
        initialRequest = nil
        metadataRequest?.cancel()
        metadataRequest = nil
        statsRequest?.cancel()
        statsRequest = nil
        historyRequest?.cancel()
        historyGeneration += 1
        historyRequest = nil
        isLoadingHistory = false
        diffLoadTask?.cancel()
        diffLoadTask = nil
        conflictLoadTask?.cancel()
        commitSelectTask?.cancel()
        commitFileDiffTask?.cancel()
        isLoadingCommitDiff = false
        worktreeStatusTask?.cancel()
    }

    // MARK: - Cached Derived Lists

    var changesViewMode: ChangesViewMode {
        appStore?.settings.changesViewMode ?? .changelists
    }

    var modifiedChangesCount: Int {
        changes.filter { change in
            !change.isUntracked
                && change.indexKind != .added
                && change.workTreeKind != .deleted
                && change.indexKind != .deleted
        }.count
    }

    var addedChangesCount: Int {
        changes.filter { $0.isUntracked || $0.indexKind == .added }.count
    }

    var deletedChangesCount: Int {
        changes.filter { $0.workTreeKind == .deleted || $0.indexKind == .deleted }.count
    }

    func setChangesViewMode(_ mode: ChangesViewMode) {
        guard changesViewMode != mode else { return }
        appStore?.setChangesViewMode(mode)
        if selectedFile == nil {
            autoSelectFirstFile()
        } else {
            refreshDiffForModeChange()
        }
    }

    func refreshDiffForModeChange() {
        guard let file = selectedFile, !file.isConflicted, diffTarget?.mode != changesViewMode else { return }
        selectedFileIsStaged = changesViewMode == .staging && file.isStaged && !file.isUnstaged
        refreshSelectedDiff()
    }

    var selectedFilesForChangeListCommit: [GitFileChange] {
        let protectedPaths = Set(
            changeListState.lists
                .filter(\.isExcludedFromCommit)
                .flatMap(\.filePaths)
        )
        return changes.filter {
            selectedCommitPaths.contains($0.path) && !protectedPaths.contains($0.path)
        }
    }

    /// Returns the single non-protected changelist if all currently checked files belong exclusively to it.
    var selectedCommitChangeList: ChangeList? {
        let selected = selectedFilesForChangeListCommit
        guard !selected.isEmpty else { return nil }
        let selectedSet = Set(selected.map(\.path))
        var matched: ChangeList?
        var coveredCount = 0
        for list in changeListState.lists where !list.isExcludedFromCommit {
            let hits = list.filePaths.reduce(into: 0) { count, path in
                if selectedSet.contains(path) { count += 1 }
            }
            if hits > 0 {
                if matched != nil { return nil }
                matched = list
                coveredCount = hits
            }
        }
        guard let matched, coveredCount == selectedSet.count else { return nil }
        return matched
    }

    func setUseTreeView(_ enabled: Bool) {
        guard useTreeView != enabled else { return }
        appStore?.setUseChangesTreeView(enabled)
    }

    func refreshTreeListsForSettingChange() {
        rebuildTreeLists()
    }

    func toggleTreeDirectoryCollapsed(_ collapseKey: String) {
        if collapsedTreeDirectories.contains(collapseKey) {
            collapsedTreeDirectories.remove(collapseKey)
        } else {
            collapsedTreeDirectories.insert(collapseKey)
        }
    }

    func checkState(forFilePaths paths: [String], isProtected: Bool = false) -> ChangeListCheckState {
        guard !isProtected, !paths.isEmpty else { return .none }
        var checkedCount = 0
        for path in paths {
            if selectedCommitPaths.contains(path) {
                checkedCount += 1
            }
        }
        if checkedCount == 0 { return .none }
        if checkedCount == paths.count { return .all }
        return .partial
    }

    func toggleFilesCommitSelection(_ paths: [String], isProtected: Bool = false) {
        guard !isProtected, !paths.isEmpty else { return }
        let state = checkState(forFilePaths: paths, isProtected: isProtected)
        if state == .all {
            selectedCommitPaths.subtract(paths)
            manuallyUncheckedPaths.formUnion(paths)
        } else {
            selectedCommitPaths.formUnion(paths)
            manuallyUncheckedPaths.subtract(paths)
        }
        syncCommitComposerForCurrentSelection()
    }

    func checkState(for section: ChangeListSection) -> ChangeListCheckState {
        checkState(
            forFilePaths: section.allActiveFiles.map(\.path),
            isProtected: section.list.isExcludedFromCommit
        )
    }

    private func rebuildFilteredFileLists() {
        let query = fileFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stagedRaw = changes.filter { $0.isStaged && !$0.isConflicted }
        let unstagedRaw = changes.filter { $0.isUnstaged || $0.isUntracked || $0.isConflicted }

        hasStagedChanges = !stagedRaw.isEmpty
        if query.isEmpty {
            stagedFiles = stagedRaw
            unstagedFiles = unstagedRaw
        } else {
            stagedFiles = stagedRaw.filter { $0.path.lowercased().contains(query) }
            unstagedFiles = unstagedRaw.filter { $0.path.lowercased().contains(query) }
        }
        if useTreeView {
            rebuildTreeLists(includeSections: false, stagedRaw: stagedRaw, unstagedRaw: unstagedRaw)
        }
        reconcileAndRebuildChangeLists(query: query)
    }

    private func rebuildTreeLists(
        includeSections: Bool = true,
        stagedRaw: [GitFileChange]? = nil,
        unstagedRaw: [GitFileChange]? = nil
    ) {
        guard useTreeView else {
            stagedTreeRows = []
            unstagedTreeRows = []
            allStagedTreeRows = []
            allUnstagedTreeRows = []
            if includeSections {
                rebuildChangeListSectionsOnly()
            }
            return
        }
        let query = fileFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawStaged = stagedRaw ?? changes.filter { $0.isStaged && !$0.isConflicted }
        let rawUnstaged = unstagedRaw ?? changes.filter { $0.isUnstaged || $0.isUntracked || $0.isConflicted }

        stagedTreeRows = FlatFileTreeRow.flatten(
            changes: stagedFiles,
            staged: true,
            collapsedDirectories: collapsedTreeDirectories,
            scopeKey: "staged"
        )
        unstagedTreeRows = FlatFileTreeRow.flatten(
            changes: unstagedFiles,
            staged: false,
            collapsedDirectories: collapsedTreeDirectories,
            scopeKey: "unstaged"
        )
        if query.isEmpty {
            allStagedTreeRows = stagedTreeRows
            allUnstagedTreeRows = unstagedTreeRows
        } else {
            allStagedTreeRows = FlatFileTreeRow.flatten(
                changes: rawStaged,
                staged: true,
                collapsedDirectories: collapsedTreeDirectories,
                scopeKey: "staged"
            )
            allUnstagedTreeRows = FlatFileTreeRow.flatten(
                changes: rawUnstaged,
                staged: false,
                collapsedDirectories: collapsedTreeDirectories,
                scopeKey: "unstaged"
            )
        }
        if includeSections {
            rebuildChangeListSectionsOnly(query: query)
        }
    }

    private func reconcileAndRebuildChangeLists(query: String) {
        let reconciled = ChangeListReconciler.reconcile(state: changeListState, currentChanges: changes)
        if reconciled != changeListState {
            changeListState = reconciled
            persistChangeListState()
        }

        let currentPathSet = Set(changes.map(\.path))
        manuallyUncheckedPaths.formIntersection(currentPathSet)

        let protectedPaths = Set(
            changeListState.lists
                .filter(\.isExcludedFromCommit)
                .flatMap(\.filePaths)
        )
        selectedCommitPaths.formIntersection(currentPathSet)
        selectedCommitPaths.subtract(protectedPaths)

        if let activeList = changeListState.lists.first(where: \.isActive), !activeList.isExcludedFromCommit {
            for path in activeList.filePaths where currentPathSet.contains(path) {
                if !knownActiveChangePaths.contains(path) && !manuallyUncheckedPaths.contains(path) {
                    selectedCommitPaths.insert(path)
                }
            }
        }
        knownActiveChangePaths = currentPathSet

        rebuildChangeListSectionsOnly(query: query)
    }

    private func rebuildChangeListSectionsOnly(query precomputedQuery: String? = nil) {
        let query = precomputedQuery ?? fileFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let changeByPath = Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })

        changeListSections = changeListState.lists.map { list in
            var allActive: [GitFileChange] = []
            var cleanRemembered = 0
            for path in list.filePaths {
                if let change = changeByPath[path] {
                    allActive.append(change)
                } else if list.isExcludedFromCommit {
                    cleanRemembered += 1
                }
            }
            let filtered: [GitFileChange]
            if query.isEmpty {
                filtered = allActive
            } else {
                filtered = allActive.filter { $0.path.lowercased().contains(query) }
            }
            let treeRows: [FlatFileTreeRow]
            let allTreeRows: [FlatFileTreeRow]
            if useTreeView {
                let scopeKey = "cl:\(list.id.uuidString)"
                treeRows = FlatFileTreeRow.flatten(
                    changes: filtered,
                    staged: false,
                    collapsedDirectories: collapsedTreeDirectories,
                    scopeKey: scopeKey
                )
                if query.isEmpty {
                    allTreeRows = treeRows
                } else {
                    allTreeRows = FlatFileTreeRow.flatten(
                        changes: allActive,
                        staged: false,
                        collapsedDirectories: collapsedTreeDirectories,
                        scopeKey: scopeKey
                    )
                }
            } else {
                treeRows = []
                allTreeRows = []
            }
            return ChangeListSection(
                list: list,
                files: filtered,
                allActiveFiles: allActive,
                treeRows: treeRows,
                allTreeRows: allTreeRows,
                rememberedCleanCount: cleanRemembered
            )
        }

        allUnversionedFiles = ChangeListReconciler.unversionedChanges(state: changeListState, currentChanges: changes)
        if query.isEmpty {
            unversionedFiles = allUnversionedFiles
        } else {
            unversionedFiles = allUnversionedFiles.filter { $0.path.lowercased().contains(query) }
        }
        if useTreeView {
            unversionedTreeRows = FlatFileTreeRow.flatten(
                changes: unversionedFiles,
                staged: false,
                collapsedDirectories: collapsedTreeDirectories,
                scopeKey: "unversioned"
            )
            if query.isEmpty {
                allUnversionedTreeRows = unversionedTreeRows
            } else {
                allUnversionedTreeRows = FlatFileTreeRow.flatten(
                    changes: allUnversionedFiles,
                    staged: false,
                    collapsedDirectories: collapsedTreeDirectories,
                    scopeKey: "unversioned"
                )
            }
        } else {
            unversionedTreeRows = []
            allUnversionedTreeRows = []
        }
    }

    private func persistChangeListState() {
        appStore?.saveChangeListState(changeListState, for: repository.id)
    }

    var localBranches: [GitBranch] { branches.filter { !$0.isRemote } }
    var remoteBranches: [GitBranch] { branches.filter { $0.isRemote } }

    var canCommit: Bool {
        let hasMessage = !commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isAmend { return hasMessage && !isBusy }
        if changesViewMode == .changelists {
            return hasMessage && !selectedFilesForChangeListCommit.isEmpty && !isBusy
        }
        return hasMessage && hasStagedChanges && !isBusy
    }

    // MARK: - Loading & Refresh

    // The workspace owns these reads. A transient SwiftUI tab can disappear
    // while another window or the next tab still needs the same data.
    func loadInitialIfNeeded() async {
        // Settings may have changed while this repository was in a background tab.
        refreshDiffForModeChange()
        if let initialRequest {
            await initialRequest.value
        } else if hasLoadedInitial {
            startWatchingIfNeeded()
            if appStore?.settings.autoRefreshEnabled == true {
                await syncIfStale()
            }
        } else {
            await loadInitial()
        }
    }

    func loadInitial() async {
        if let initialRequest { return await initialRequest.value }
        guard !Task.isCancelled else { return }
        let path = repository.path
        let request = Task {
            guard !Task.isCancelled else { return }
            async let status: Void = refreshStatusAndChanges()
            async let metadata: Void = loadBranchesAndMeta()
            async let history: Void = loadHistoryIfNeeded()
            _ = await (status, metadata, history)
            guard !Task.isCancelled else { return }
            let fingerprint = await GitService.refsFingerprint(at: path, currentBranch: statusSummary.currentBranch)
            guard !Task.isCancelled else { return }
            initialRequest = nil
            guard path == repository.path else { return }
            lastKnownRefsFingerprint = fingerprint
            lastAutoSyncAt = Date()
            hasLoadedInitial = true
            startWatchingIfNeeded()
        }
        initialRequest = request
        await request.value
    }

    func refreshAll() async {
        await refreshStatusAndChanges()
        switch selectedTab {
        case .changes:
            await diffLoadTask?.value
            await loadBranchesAndMeta(force: true)
        case .history:
            await loadHistory(reset: true)
            await loadBranchesAndMeta(force: true)
        case .branches:
            await loadBranchesAndMeta(force: true)
        case .stats:
            await loadStats(force: true)
            await loadBranchesAndMeta(force: true)
        }
        if !statusSummary.isMissing {
            lastKnownRefsFingerprint = await GitService.refsFingerprint(
                at: repository.path,
                currentBranch: statusSummary.currentBranch
            )
        }
        lastAutoSyncAt = Date()
    }

    func refreshStatusAndChanges() async {
        let path = repository.path
        async let operation = GitService.operationInProgress(at: path)
        let snapshot = await GitService.workspaceSnapshot(at: path)
        let currentOperation = await operation
        guard !Task.isCancelled, path == repository.path else { return }
        if statusSummary != snapshot.summary { statusSummary = snapshot.summary }
        if appStore?.statusSummaries[repository.id] != snapshot.summary {
            appStore?.statusSummaries[repository.id] = snapshot.summary
        }
        guard !snapshot.summary.isMissing else {
            refreshSelectedDiff()
            return
        }
        if operationInProgress != currentOperation { operationInProgress = currentOperation }
        // Rebuilding the file trees and reconciling changelists is unnecessary
        // when only file contents changed. Always reload the selected diff below.
        if !hasLoadedInitial || changes != snapshot.changes { changes = snapshot.changes }

        if let sel = selectedFile {
            let stillExists: GitFileChange?
            if changesViewMode == .changelists {
                stillExists = snapshot.changes.first { $0.path == sel.path }
            } else {
                stillExists = snapshot.changes.first {
                    $0.path == sel.path && (selectedFileIsStaged ? $0.isStaged : ($0.isUnstaged || $0.isUntracked || $0.isConflicted))
                }
            }
            if let updated = stillExists {
                if sel != updated { selectedFile = updated }
                refreshSelectedDiff()
                if updated.isConflicted {
                    if activeConflictFile?.path != updated.path
                        || activeConflictFile == nil
                        || activeConflictFile?.hasAnySelection == false {
                        loadConflictFile(for: updated, force: true)
                    }
                } else {
                    conflictLoadTask?.cancel()
                    activeConflictFile = nil
                }
            } else {
                activeConflictFile = nil
                autoSelectFirstFile()
            }
        } else {
            activeConflictFile = nil
            autoSelectFirstFile()
        }
    }

    private func autoSelectFirstFile() {
        if changesViewMode == .changelists {
            if let first = changeListSections.first(where: { !$0.files.isEmpty })?.files.first
                ?? unversionedFiles.first
                ?? changes.first {
                selectFile(first, staged: false)
            } else {
                selectedFile = nil
                refreshSelectedDiff()
            }
            return
        }
        if let firstUnstaged = unstagedFiles.first {
            selectFile(firstUnstaged, staged: false)
        } else if let firstStaged = stagedFiles.first {
            selectFile(firstStaged, staged: true)
        } else {
            selectedFile = nil
            refreshSelectedDiff()
        }
    }

    func selectFile(_ file: GitFileChange, staged: Bool) {
        selectedFile = file
        selectedFileIsStaged = staged
        refreshSelectedDiff()
        if file.isConflicted {
            loadConflictFile(for: file, force: true)
        } else {
            conflictLoadTask?.cancel()
            activeConflictFile = nil
        }
    }

    func selectFirstConflictedFile() {
        if let first = conflictedFiles.first {
            selectFile(first, staged: false)
        }
    }

    func loadConflictFile(for file: GitFileChange, force: Bool = false) {
        if !force && activeConflictFile?.path == file.path && activeConflictFile?.hasAnySelection == true {
            return
        }
        conflictLoadTask?.cancel()
        isLoadingConflict = true
        let repoPath = repository.path
        let filePath = file.path
        conflictLoadTask = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                ConflictParser.loadFromDisk(repoPath: repoPath, filePath: filePath)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.activeConflictFile = parsed
            self.isLoadingConflict = false
        }
    }

    func setConflictChoice(_ choice: ConflictResolutionChoice, forBlockId blockId: Int) {
        guard var current = activeConflictFile else { return }
        for idx in current.segments.indices {
            if case var .conflict(block) = current.segments[idx], block.id == blockId {
                block.choice = choice
                current.segments[idx] = .conflict(block)
                activeConflictFile = current
                return
            }
        }
    }

    func resolveAllConflictBlocks(with choice: ConflictResolutionChoice) {
        guard var current = activeConflictFile else { return }
        for idx in current.segments.indices {
            if case var .conflict(block) = current.segments[idx] {
                block.choice = choice
                current.segments[idx] = .conflict(block)
            }
        }
        activeConflictFile = current
    }

    func resetAllConflictChoices() {
        resolveAllConflictBlocks(with: .unresolved)
    }

    func saveAndStageResolvedConflict() async {
        guard let conflictFile = activeConflictFile else { return }
        guard conflictFile.allResolved, let rendered = ConflictParser.render(file: conflictFile) else {
            appStore?.showToast(
                L10n.t("请先解决文件中的所有冲突块", "Resolve all conflict blocks in this file first"),
                isError: true
            )
            return
        }
        if ConflictParser.containsConflictMarkers(rendered) {
            appStore?.showToast(
                L10n.t("内容中仍包含冲突标记（<<<<<<< / ======= / >>>>>>>），请先清理", "Content still contains conflict markers; clean them before saving"),
                isError: true
            )
            return
        }

        isBusy = true
        busyMessage = L10n.t("正在保存并标记已解决...", "Saving and staging resolved file...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
        }

        do {
            try await GitService.saveResolvedFileAndStage(
                at: repository.path,
                filePath: conflictFile.path,
                content: rendered
            )
            activeConflictFile = nil
            await refreshStatusAndChanges()
            lastAutoSyncAt = Date()
            if hasConflicts {
                selectFirstConflictedFile()
                appStore?.showToast(L10n.t("已解决 \(conflictFile.path)，还有 \(conflictedFiles.count) 个冲突待处理", "Resolved \(conflictFile.path); \(conflictedFiles.count) remaining"))
            } else {
                prefillOperationCommitMessageIfEmpty()
                appStore?.showToast(L10n.t("全部冲突已解决，可以点击完成合并/继续操作", "All conflicts resolved; ready to continue"))
            }
        } catch {
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func markConflictedFileResolved(_ file: GitFileChange) async {
        let onDisk = ConflictParser.loadFromDisk(repoPath: repository.path, filePath: file.path)
        if onDisk.existsOnDisk && !onDisk.isBinary && onDisk.totalConflictCount > 0 {
            appStore?.showToast(
                L10n.t("文件中仍有 \(onDisk.totalConflictCount) 处冲突标记，请先解决后再标记", "\(onDisk.totalConflictCount) conflict marker(s) remain in this file"),
                isError: true
            )
            activeConflictFile = onDisk
            return
        }

        isBusy = true
        busyMessage = L10n.t("正在标记为已解决...", "Marking as resolved...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
        }

        do {
            if onDisk.existsOnDisk {
                try await GitService.stageFile(at: repository.path, filePath: file.path)
            } else {
                try await GitService.resolveConflictByDeleting(at: repository.path, filePath: file.path)
            }
            activeConflictFile = nil
            await refreshStatusAndChanges()
            lastAutoSyncAt = Date()
            if hasConflicts {
                selectFirstConflictedFile()
                appStore?.showToast(L10n.t("已标记解决，还有 \(conflictedFiles.count) 个冲突待处理", "Marked resolved; \(conflictedFiles.count) remaining"))
            } else {
                prefillOperationCommitMessageIfEmpty()
                appStore?.showToast(L10n.t("全部冲突已解决，可以继续完成操作", "All conflicts resolved; ready to continue"))
            }
        } catch {
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func resolveWholeFileConflict(_ file: GitFileChange, strategy: WholeFileConflictStrategy) async {
        isBusy = true
        busyMessage = L10n.t("正在应用冲突决策...", "Applying conflict resolution...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
        }

        do {
            switch strategy {
            case .ours:
                try await GitService.resolveConflictUsingOurs(at: repository.path, filePath: file.path)
            case .theirs:
                try await GitService.resolveConflictUsingTheirs(at: repository.path, filePath: file.path)
            case .delete:
                try await GitService.resolveConflictByDeleting(at: repository.path, filePath: file.path)
            }
            activeConflictFile = nil
            await refreshStatusAndChanges()
            lastAutoSyncAt = Date()
            if hasConflicts {
                selectFirstConflictedFile()
                appStore?.showToast(L10n.t("已处理 \(file.fileName)，还有 \(conflictedFiles.count) 个冲突待处理", "Resolved \(file.fileName); \(conflictedFiles.count) remaining"))
            } else {
                prefillOperationCommitMessageIfEmpty()
                appStore?.showToast(L10n.t("全部冲突已解决，可以继续完成操作", "All conflicts resolved; ready to continue"))
            }
        } catch {
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func abortCurrentOperation() async {
        guard let op = operationInProgress else { return }
        await performAction(op.kind.abortTitle(in: L10n.current)) {
            try await GitService.abortOperation(at: self.repository.path, kind: op.kind)
            self.activeConflictFile = nil
            await self.loadBranchesAndMeta(force: true)
            if self.historyLoadedOnce {
                await self.loadHistory(reset: true, preserveSelection: true)
            }
        }
    }

    func continueCurrentOperation() async {
        guard let op = operationInProgress else { return }
        guard !hasConflicts else {
            appStore?.showToast(
                L10n.t("仍有 \(conflictedFiles.count) 个冲突文件未解决", "\(conflictedFiles.count) conflicted file(s) remain"),
                isError: true
            )
            return
        }

        isBusy = true
        busyMessage = op.kind.continueTitle(in: L10n.current)
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
            if !pendingWatcherKinds.isEmpty {
                Task { [weak self] in
                    await self?.drainPendingWatcherEvents()
                }
            }
        }

        do {
            try await GitService.continueOperation(at: repository.path, kind: op.kind)
            activeConflictFile = nil
            await refreshStatusAndChanges()
            await loadBranchesAndMeta(force: true)
            if historyLoadedOnce {
                await loadHistory(reset: true, preserveSelection: true)
            }
            if !statusSummary.isMissing {
                lastKnownRefsFingerprint = await GitService.refsFingerprint(
                    at: repository.path,
                    currentBranch: statusSummary.currentBranch
                )
            }
            lastAutoSyncAt = Date()
            appStore?.showToast(L10n.t("\(op.kind.continueTitle(in: L10n.current))完成", "\(op.kind.continueTitle(in: L10n.current)) completed"))
        } catch {
            await refreshStatusAndChanges()
            if hasConflicts {
                selectedTab = .changes
                selectFirstConflictedFile()
                errorMessage = nil
                appStore?.showToast(
                    L10n.t("下一步仍存在 \(conflictedFiles.count) 个冲突文件，请继续解决", "\(conflictedFiles.count) conflict(s) detected in the next step")
                )
            } else {
                errorMessage = error.localizedDescription
                appStore?.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func prefillOperationCommitMessageIfEmpty() {
        guard commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let defaultMsg = operationInProgress?.defaultCommitMessage else {
            return
        }
        let cleanLines = defaultMsg
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let cleaned = cleanLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let parts = cleaned.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        commitSummary = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if parts.count > 1 {
            commitBody = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func refreshSelectedDiff() {
        diffLoadTask?.cancel()
        let target = selectedDiffTarget
        if diffTarget != target {
            diffTarget = target
            diffFiles = []
        }
        guard let target else {
            diffLoadTask = nil
            return
        }
        diffLoadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let files: [DiffFile]?
            if target.mode == .changelists {
                files = try? await GitService.diffAgainstHead(at: target.path, file: target.file)
            } else {
                files = try? await GitService.diff(at: target.path, file: target.file, staged: target.staged)
            }
            guard !Task.isCancelled, let self else { return }
            self.diffLoadTask = nil
            guard target == self.selectedDiffTarget else {
                self.diffTarget = nil
                self.diffFiles = []
                return
            }
            self.diffFiles = files ?? []
        }
    }

    // MARK: - Staging & Hunk Actions

    func performAction(
        _ label: String,
        successMessage: ((RepositoryStatusSummary) throws -> String)? = nil,
        operation: @escaping () async throws -> Void
    ) async {
        isBusy = true
        busyMessage = label
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
            if !pendingWatcherKinds.isEmpty {
                Task { [weak self] in
                    await self?.drainPendingWatcherEvents()
                }
            }
        }
        do {
            try await operation()
            await refreshStatusAndChanges()
            if !statusSummary.isMissing {
                lastKnownRefsFingerprint = await GitService.refsFingerprint(
                    at: repository.path,
                    currentBranch: statusSummary.currentBranch
                )
            }
            lastAutoSyncAt = Date()
            let message = try successMessage?(statusSummary) ?? L10n.t("\(label)完成", "\(label) completed")
            appStore?.showToast(message)
        } catch {
            await refreshStatusAndChanges()
            if hasConflicts {
                selectedTab = .changes
                selectFirstConflictedFile()
                errorMessage = nil
                appStore?.showToast(
                    L10n.t(
                        "检测到 \(conflictedFiles.count) 个冲突文件，请在右侧解决冲突",
                        "Detected \(conflictedFiles.count) conflicted file(s); resolve them on the right"
                    )
                )
            } else {
                errorMessage = error.localizedDescription
                appStore?.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func stageFile(_ file: GitFileChange) async {
        do {
            try await GitService.stageFile(at: repository.path, filePath: file.path)
            await refreshStatusAndChanges()
        } catch {
            appStore?.showToast(L10n.t("暂存失败：\(error.localizedDescription)", "Stage failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func unstageFile(_ file: GitFileChange) async {
        do {
            try await GitService.unstageFile(at: repository.path, filePath: file.path)
            await refreshStatusAndChanges()
        } catch {
            appStore?.showToast(L10n.t("取消暂存失败：\(error.localizedDescription)", "Unstage failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func stageAll() async {
        do {
            try await GitService.stageAll(at: repository.path)
            await refreshStatusAndChanges()
        } catch {
            appStore?.showToast(L10n.t("全部暂存失败：\(error.localizedDescription)", "Stage all failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func unstageAll() async {
        do {
            try await GitService.unstageAll(at: repository.path)
            await refreshStatusAndChanges()
        } catch {
            appStore?.showToast(L10n.t("取消全部暂存失败：\(error.localizedDescription)", "Unstage all failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func discardFile(_ file: GitFileChange) async {
        do {
            try await GitService.discardFile(at: repository.path, file: file)
            await refreshStatusAndChanges()
            appStore?.showToast(L10n.t("已丢弃 \(file.fileName) 的改动", "Discarded changes in \(file.fileName)"))
        } catch {
            appStore?.showToast(L10n.t("丢弃失败：\(error.localizedDescription)", "Discard failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func stageHunk(file: DiffFile, hunk: DiffHunk) async {
        do {
            try await GitService.stageHunk(at: repository.path, filePath: file.newPath, oldPath: file.oldPath, hunk: hunk)
            await refreshStatusAndChanges()
            appStore?.showToast(L10n.t("已暂存该代码块", "Staged hunk"))
        } catch {
            appStore?.showToast(L10n.t("暂存代码块失败：\(error.localizedDescription)", "Stage hunk failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func unstageHunk(file: DiffFile, hunk: DiffHunk) async {
        do {
            try await GitService.unstageHunk(at: repository.path, filePath: file.newPath, oldPath: file.oldPath, hunk: hunk)
            await refreshStatusAndChanges()
            appStore?.showToast(L10n.t("已取消暂存该代码块", "Unstaged hunk"))
        } catch {
            appStore?.showToast(L10n.t("取消暂存失败：\(error.localizedDescription)", "Unstage hunk failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func discardHunk(file: DiffFile, hunk: DiffHunk) async {
        do {
            try await GitService.discardHunk(at: repository.path, filePath: file.newPath, oldPath: file.oldPath, hunk: hunk)
            await refreshStatusAndChanges()
            appStore?.showToast(L10n.t("已回滚该代码块", "Discarded hunk"))
        } catch {
            appStore?.showToast(L10n.t("回滚代码块失败：\(error.localizedDescription)", "Discard hunk failed: \(error.localizedDescription)"), isError: true)
        }
    }

    // MARK: - Commit & AI

    func toggleAmend(_ enabled: Bool) async {
        isAmend = enabled
        if enabled && commitSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let last = await GitService.lastCommitMessage(at: repository.path)
            commitSummary = last.subject
            commitBody = last.body
        }
    }

    func submitCommit() async {
        guard canCommit else { return }
        let summary = commitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = commitBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullMessage = body.isEmpty ? summary : "\(summary)\n\n\(body)"

        let shouldPush = pushAfterCommit
        let amend = isAmend
        isBusy = true
        busyMessage = amend ? L10n.t("正在修补提交...", "Amending commit...") : L10n.t("正在提交...", "Committing...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
            if !pendingWatcherKinds.isEmpty {
                Task { [weak self] in
                    await self?.drainPendingWatcherEvents()
                }
            }
        }

        do {
            let usingChangeLists = changesViewMode == .changelists
            let committedListId = usingChangeLists ? selectedCommitChangeList?.id : nil
            let committedFiles = usingChangeLists ? selectedFilesForChangeListCommit : []
            if usingChangeLists {
                try await GitService.commitSelectedFiles(
                    at: repository.path,
                    files: committedFiles,
                    message: fullMessage,
                    amend: amend
                )
                let committedPaths = Set(committedFiles.map(\.path))
                selectedCommitPaths.subtract(committedPaths)
                manuallyUncheckedPaths.subtract(committedPaths)
                if let committedListId {
                    draftMessagesByChangeList.removeValue(forKey: committedListId)
                }
                activeDraftChangeListId = nil
            } else {
                try await GitService.commit(at: repository.path, message: fullMessage, amend: amend)
            }
            commitSummary = ""
            commitBody = ""
            isAmend = false
            if shouldPush {
                busyMessage = L10n.t("正在推送...", "Pushing...")
                try await GitService.push(at: repository.path)
                appStore?.showToast(L10n.t("已提交并推送到远端", "Committed and pushed to remote"))
            } else {
                appStore?.showToast(L10n.t("提交成功", "Commit succeeded"))
            }
            await refreshStatusAndChanges()
            if historyLoadedOnce {
                await loadHistory(reset: true)
            }
            await loadBranchesAndMeta(force: true)
            if !statusSummary.isMissing {
                lastKnownRefsFingerprint = await GitService.refsFingerprint(
                    at: repository.path,
                    currentBranch: statusSummary.currentBranch
                )
            }
            lastAutoSyncAt = Date()
            Task { await appStore?.loadGlobalStats(force: true) }
        } catch {
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func generateCommitMessageWithAI() async {
        guard let config = appStore?.settings.aiConfig else { return }
        if changesViewMode == .changelists && selectedFilesForChangeListCommit.isEmpty {
            appStore?.showToast(
                L10n.t("请先勾选至少一个待提交的文件", "Select at least one file to commit first"),
                isError: true
            )
            return
        }
        isGeneratingAI = true
        defer { isGeneratingAI = false }
        do {
            let diff: String
            if changesViewMode == .changelists {
                diff = try await GitService.diffRawForFiles(
                    at: repository.path,
                    files: selectedFilesForChangeListCommit
                )
            } else {
                diff = try await GitService.stagedDiffRaw(at: repository.path)
            }
            let generated = try await AICommitService.generateCommitMessage(diff: diff, config: config)
            let lines = generated.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            commitSummary = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? generated
            if lines.count > 1 {
                commitBody = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            appStore?.showToast(L10n.t("AI 已生成提交信息", "AI generated commit message"))
        } catch {
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Changelist Actions

    func createChangeList(
        name: String,
        comment: String,
        accentIndex: Int,
        setActive: Bool,
        excludeFromCommit: Bool,
        initialPaths: [String] = []
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        let newList = ChangeList(
            name: trimmedName,
            comment: comment.trimmingCharacters(in: .whitespacesAndNewlines),
            accentIndex: accentIndex,
            isDefault: false,
            isActive: false,
            isExcludedFromCommit: excludeFromCommit,
            filePaths: []
        )

        var updated = changeListState
        updated.lists.append(newList)
        if !initialPaths.isEmpty {
            updated = ChangeListReconciler.moveFiles(initialPaths, to: newList.id, in: updated)
        }
        if setActive {
            updated = ChangeListReconciler.setActive(listId: newList.id, in: updated)
        }
        changeListState = ChangeListReconciler.normalize(updated)
        if excludeFromCommit {
            selectedCommitPaths.subtract(initialPaths)
        } else if !initialPaths.isEmpty {
            let initialSet = Set(initialPaths)
            let allCurrentPaths = Set(changes.map(\.path))
            let otherPaths = allCurrentPaths.subtracting(initialSet)
            selectedCommitPaths = initialSet.intersection(allCurrentPaths)
            manuallyUncheckedPaths.formUnion(otherPaths)
            manuallyUncheckedPaths.subtract(initialSet)
        } else if setActive {
            selectedCommitPaths.formUnion(initialPaths)
            manuallyUncheckedPaths.subtract(initialPaths)
        }
        persistChangeListState()
        rebuildChangeListSectionsOnly()
        if !excludeFromCommit && !initialPaths.isEmpty {
            syncCommitComposerForCurrentSelection()
        }
        appStore?.showToast(L10n.t("已创建变更列表「\(trimmedName)」", "Created changelist \"\(trimmedName)\""))
    }

    func updateChangeList(
        id: UUID,
        name: String,
        comment: String,
        accentIndex: Int,
        setActive: Bool,
        excludeFromCommit: Bool
    ) {
        guard let idx = changeListState.lists.firstIndex(where: { $0.id == id }) else { return }
        var updated = changeListState
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if updated.lists[idx].isDefault {
            updated.lists[idx].name = trimmedName
        } else if !trimmedName.isEmpty {
            updated.lists[idx].name = trimmedName
        }
        updated.lists[idx].comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.lists[idx].accentIndex = accentIndex
        updated.lists[idx].isExcludedFromCommit = excludeFromCommit

        let memberPaths = updated.lists[idx].filePaths
        if setActive {
            updated = ChangeListReconciler.setActive(listId: id, in: updated)
        }
        let reconciled = ChangeListReconciler.reconcile(state: updated, currentChanges: changes)
        changeListState = reconciled
        if excludeFromCommit {
            selectedCommitPaths.subtract(memberPaths)
        }
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func deleteChangeList(id: UUID) {
        guard let target = changeListState.lists.first(where: { $0.id == id }), !target.isDefault else { return }
        let displayName = target.displayName(in: L10n.current)
        let updated = ChangeListReconciler.deleteList(listId: id, in: changeListState)
        draftMessagesByChangeList.removeValue(forKey: id)
        if activeDraftChangeListId == id {
            activeDraftChangeListId = nil
        }
        changeListState = ChangeListReconciler.reconcile(state: updated, currentChanges: changes)
        persistChangeListState()
        rebuildChangeListSectionsOnly()
        syncCommitComposerForCurrentSelection()
        appStore?.showToast(L10n.t("已删除变更列表「\(displayName)」", "Deleted changelist \"\(displayName)\""))
    }

    func setActiveChangeList(id: UUID) {
        changeListState = ChangeListReconciler.setActive(listId: id, in: changeListState)
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func toggleChangeListCollapsed(id: UUID) {
        guard let idx = changeListState.lists.firstIndex(where: { $0.id == id }) else { return }
        changeListState.lists[idx].isCollapsed.toggle()
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func setAllChangeListsCollapsed(_ collapsed: Bool) {
        for idx in changeListState.lists.indices {
            changeListState.lists[idx].isCollapsed = collapsed
        }
        isUnversionedCollapsed = collapsed
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func toggleChangeListProtection(id: UUID) {
        guard let idx = changeListState.lists.firstIndex(where: { $0.id == id }) else { return }
        let newValue = !changeListState.lists[idx].isExcludedFromCommit
        changeListState.lists[idx].isExcludedFromCommit = newValue
        let memberPaths = changeListState.lists[idx].filePaths
        if newValue {
            selectedCommitPaths.subtract(memberPaths)
        }
        changeListState = ChangeListReconciler.reconcile(state: changeListState, currentChanges: changes)
        persistChangeListState()
        rebuildChangeListSectionsOnly()
        let name = changeListState.lists.first(where: { $0.id == id })?.displayName(in: L10n.current) ?? ""
        appStore?.showToast(
            newValue
                ? L10n.t("已开启「\(name)」不提交保护", "Protected \"\(name)\" from commits")
                : L10n.t("已关闭「\(name)」不提交保护", "Removed commit protection from \"\(name)\"")
        )
    }

    func pruneRememberedPaths(for id: UUID) {
        let currentPathSet = Set(changes.map(\.path))
        changeListState = ChangeListReconciler.pruneCleanRememberedPaths(
            listId: id,
            currentPathSet: currentPathSet,
            in: changeListState
        )
        persistChangeListState()
        rebuildChangeListSectionsOnly()
        appStore?.showToast(L10n.t("已清理已还原的历史保护路径", "Cleared clean remembered paths"))
    }

    func moveFiles(_ paths: [String], to listId: UUID) {
        guard !paths.isEmpty,
              let targetList = changeListState.lists.first(where: { $0.id == listId }) else { return }
        let updated = ChangeListReconciler.moveFiles(paths, to: listId, in: changeListState)
        guard updated != changeListState else { return }
        changeListState = updated
        if targetList.isExcludedFromCommit {
            selectedCommitPaths.subtract(paths)
        } else if targetList.isActive {
            selectedCommitPaths.formUnion(paths)
            manuallyUncheckedPaths.subtract(paths)
        }
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func toggleFileCommitSelection(_ path: String, in list: ChangeList) {
        guard !list.isExcludedFromCommit else { return }
        if selectedCommitPaths.contains(path) {
            selectedCommitPaths.remove(path)
            manuallyUncheckedPaths.insert(path)
        } else {
            selectedCommitPaths.insert(path)
            manuallyUncheckedPaths.remove(path)
        }
        syncCommitComposerForCurrentSelection()
    }

    func toggleChangeListCommitSelection(_ section: ChangeListSection) {
        guard !section.list.isExcludedFromCommit else { return }
        let paths = section.allActiveFiles.map(\.path)
        guard !paths.isEmpty else { return }
        let state = checkState(for: section)
        if state == .all {
            selectedCommitPaths.subtract(paths)
            manuallyUncheckedPaths.formUnion(paths)
        } else {
            selectedCommitPaths.formUnion(paths)
            manuallyUncheckedPaths.subtract(paths)
        }
        syncCommitComposerForCurrentSelection()
    }

    func selectOnlyChangeListForCommit(_ section: ChangeListSection, focusComposer: Bool = false) {
        guard !section.list.isExcludedFromCommit else { return }
        let targetPaths = Set(section.allActiveFiles.map(\.path))
        guard !targetPaths.isEmpty else { return }

        let allCurrentPaths = Set(changes.map(\.path))
        let otherPaths = allCurrentPaths.subtracting(targetPaths)
        selectedCommitPaths = targetPaths
        manuallyUncheckedPaths.formUnion(otherPaths)
        manuallyUncheckedPaths.subtract(targetPaths)

        syncCommitComposerForCurrentSelection()
        if focusComposer {
            commitComposerFocusToken &+= 1
        }
    }

    func selectOnlyFilesForCommit(_ paths: [String], focusComposer: Bool = false) {
        let protectedPaths = Set(
            changeListState.lists
                .filter(\.isExcludedFromCommit)
                .flatMap(\.filePaths)
        )
        let currentPaths = Set(changes.map(\.path))
        let targetPaths = Set(paths).intersection(currentPaths).subtracting(protectedPaths)
        guard !targetPaths.isEmpty else { return }

        let otherPaths = currentPaths.subtracting(targetPaths)
        selectedCommitPaths = targetPaths
        manuallyUncheckedPaths.formUnion(otherPaths)
        manuallyUncheckedPaths.subtract(targetPaths)

        syncCommitComposerForCurrentSelection()
        if focusComposer {
            commitComposerFocusToken &+= 1
        }
    }

    private func syncCommitComposerForCurrentSelection() {
        guard let target = selectedCommitChangeList else {
            if let activeId = activeDraftChangeListId {
                saveCommitDraft(for: activeId)
            }
            return
        }

        if let activeId = activeDraftChangeListId {
            if activeId == target.id {
                return
            }
            saveCommitDraft(for: activeId)
        }

        activeDraftChangeListId = target.id

        if let saved = draftMessagesByChangeList[target.id],
           (!saved.summary.isEmpty || !saved.body.isEmpty) {
            commitSummary = saved.summary
            commitBody = saved.body
            return
        }

        let trimmedComment = target.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedComment.isEmpty {
            let parts = trimmedComment.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            commitSummary = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmedComment
            commitBody = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return
        }

        if !target.isDefault {
            commitSummary = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
            commitBody = ""
        } else {
            commitSummary = ""
            commitBody = ""
        }
    }

    private func saveCommitDraft(for listId: UUID) {
        let summary = commitSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = commitBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.isEmpty && body.isEmpty {
            draftMessagesByChangeList.removeValue(forKey: listId)
        } else {
            draftMessagesByChangeList[listId] = (commitSummary, commitBody)
        }
    }

    // MARK: - Patch & Source File Actions

    func copyPatchToClipboard(for files: [GitFileChange]) async {
        guard !files.isEmpty else { return }
        do {
            let patch = try await GitService.generatePatch(at: repository.path, files: files)
            guard !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                appStore?.showToast(L10n.t("所选文件没有可生成的补丁内容", "No patch content available for selected files"), isError: true)
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(patch, forType: .string)
            appStore?.showToast(
                L10n.t("已复制 \(files.count) 个文件的补丁到剪贴板", "Copied patch for \(files.count) file(s) to clipboard")
            )
        } catch {
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func exportPatch(for files: [GitFileChange], defaultName: String) async {
        guard !files.isEmpty else { return }
        do {
            let patch = try await GitService.generatePatch(at: repository.path, files: files)
            guard !patch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                appStore?.showToast(L10n.t("所选文件没有可导出的补丁内容", "No patch content available to export"), isError: true)
                return
            }
            let sanitized = defaultName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let baseName = sanitized.isEmpty ? "changes" : sanitized

            let panel = NSSavePanel()
            panel.title = L10n.t("从本地更改创建补丁", "Create Patch from Local Changes")
            panel.nameFieldStringValue = baseName.hasSuffix(".patch") ? baseName : "\(baseName).patch"
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            if let patchType = UTType(filenameExtension: "patch") {
                panel.allowedContentTypes = [patchType, .plainText]
            } else {
                panel.allowedContentTypes = [.plainText]
            }
            guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
            try patch.write(to: destinationURL, atomically: true, encoding: .utf8)
            appStore?.showToast(
                L10n.t("已保存补丁：\(destinationURL.lastPathComponent)", "Saved patch: \(destinationURL.lastPathComponent)")
            )
        } catch {
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func openSourceFile(_ file: GitFileChange) {
        let fullURL = URL(fileURLWithPath: repository.path).appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: fullURL.path) else {
            appStore?.showToast(L10n.t("文件已不存在或已被删除", "File does not exist or has been deleted"), isError: true)
            return
        }
        NSWorkspace.shared.open(fullURL)
    }

    func revealSourceFileInFinder(_ file: GitFileChange) {
        let fullURL = URL(fileURLWithPath: repository.path).appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: fullURL.path) else {
            appStore?.showToast(L10n.t("文件已不存在或已被删除", "File does not exist or has been deleted"), isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([fullURL])
    }

    func stashChangeList(_ section: ChangeListSection) async {
        let paths = section.allActiveFiles.map(\.path)
        guard !paths.isEmpty else { return }
        let name = section.list.displayName(in: L10n.current)
        await performAction(L10n.t("贮藏「\(name)」", "Stash \"\(name)\"")) {
            try await GitService.stashFiles(
                at: self.repository.path,
                filePaths: paths,
                message: name,
                includeUntracked: true
            )
            self.selectedCommitPaths.subtract(paths)
            self.manuallyUncheckedPaths.subtract(paths)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func discardChangeList(_ section: ChangeListSection) async {
        let filesToDiscard = section.allActiveFiles
        guard !filesToDiscard.isEmpty else { return }
        let name = section.list.displayName(in: L10n.current)
        await performAction(L10n.t("丢弃「\(name)」改动", "Discard \"\(name)\"")) {
            for file in filesToDiscard {
                try await GitService.discardFile(at: self.repository.path, file: file)
            }
            let discardedPaths = Set(filesToDiscard.map(\.path))
            self.selectedCommitPaths.subtract(discardedPaths)
            self.manuallyUncheckedPaths.subtract(discardedPaths)
        }
    }

    // MARK: - Unversioned Files Group Actions

    func unversionedCheckState() -> ChangeListCheckState {
        guard !allUnversionedFiles.isEmpty else { return .none }
        var checked = 0
        for file in allUnversionedFiles {
            if selectedCommitPaths.contains(file.path) {
                checked += 1
            }
        }
        if checked == 0 { return .none }
        if checked == allUnversionedFiles.count { return .all }
        return .partial
    }

    func toggleUnversionedSelection() {
        let paths = allUnversionedFiles.map(\.path)
        guard !paths.isEmpty else { return }
        if unversionedCheckState() == .all {
            selectedCommitPaths.subtract(paths)
            manuallyUncheckedPaths.formUnion(paths)
        } else {
            selectedCommitPaths.formUnion(paths)
            manuallyUncheckedPaths.subtract(paths)
        }
        syncCommitComposerForCurrentSelection()
    }

    func toggleUnversionedFileSelection(_ path: String) {
        if selectedCommitPaths.contains(path) {
            selectedCommitPaths.remove(path)
            manuallyUncheckedPaths.insert(path)
        } else {
            selectedCommitPaths.insert(path)
            manuallyUncheckedPaths.remove(path)
        }
        syncCommitComposerForCurrentSelection()
    }

    func moveFilesToUnversioned(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let updated = ChangeListReconciler.unassignFiles(paths, in: changeListState)
        guard updated != changeListState else { return }
        changeListState = updated
        persistChangeListState()
        rebuildChangeListSectionsOnly()
    }

    func stageUnversionedFiles() async {
        let filesToStage = allUnversionedFiles
        guard !filesToStage.isEmpty else { return }
        await performAction(L10n.t("加入版本控制", "Add to version control")) {
            for file in filesToStage {
                try await GitService.stageFile(at: self.repository.path, filePath: file.path)
            }
        }
    }

    func stashUnversionedFiles() async {
        let paths = allUnversionedFiles.map(\.path)
        guard !paths.isEmpty else { return }
        await performAction(L10n.t("贮藏未版本控制文件", "Stash unversioned files")) {
            try await GitService.stashFiles(
                at: self.repository.path,
                filePaths: paths,
                message: L10n.t("未版本控制的文件", "Unversioned Files"),
                includeUntracked: true
            )
            self.selectedCommitPaths.subtract(paths)
            self.manuallyUncheckedPaths.subtract(paths)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func discardUnversionedFiles() async {
        let filesToDiscard = allUnversionedFiles
        guard !filesToDiscard.isEmpty else { return }
        await performAction(L10n.t("将未版本控制文件移到废纸篓", "Move unversioned files to Trash")) {
            for file in filesToDiscard {
                try await GitService.discardFile(at: self.repository.path, file: file)
            }
            let paths = Set(filesToDiscard.map(\.path))
            self.selectedCommitPaths.subtract(paths)
            self.manuallyUncheckedPaths.subtract(paths)
        }
    }

    // MARK: - Sync Actions

    func pull(rebase: Bool = false) async {
        await performAction(rebase ? "Pull (Rebase)" : L10n.t("拉取", "Pull")) {
            try await GitService.pull(at: self.repository.path, rebase: rebase)
            if self.historyLoadedOnce { await self.loadHistory(reset: true) }
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func push(tags: Bool = false, forceWithLease: Bool = false) async {
        await performAction(forceWithLease ? L10n.t("强推 (with-lease)", "Force push (with-lease)") : L10n.t("推送", "Push")) {
            try await GitService.push(at: self.repository.path, tags: tags, forceWithLease: forceWithLease)
            if self.historyLoadedOnce { await self.loadHistory(reset: true, preserveSelection: true) }
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func fetch(prune: Bool = true) async {
        await performAction(L10n.t("抓取远端", "Fetch")) {
            try await GitService.fetch(at: self.repository.path, prune: prune)
            if self.historyLoadedOnce { await self.loadHistory(reset: true, preserveSelection: true) }
            await self.loadBranchesAndMeta(force: true)
        }
    }

    // MARK: - History

    func loadHistoryIfNeeded() async {
        if !historyLoadedOnce && !isLoadingHistory {
            await loadHistory(reset: true)
        }
    }

    func loadHistory(reset: Bool = false, preserveSelection: Bool = false) async {
        if !reset && (isLoadingHistory || historySearchPending || nextHistoryOffset == nil) { return }
        historyRequest?.cancel()
        historyGeneration += 1
        let generation = historyGeneration
        isLoadingHistory = true
        defer {
            if generation == historyGeneration {
                isLoadingHistory = false
                historyRequest = nil
            }
        }

        let query = historyFilter
        let previousCommitHash = reset ? selectedCommit?.hash : nil
        let wasSelectingUncommitted = query.isEmpty && reset && isSelectingUncommittedInHistory
        let offset = reset ? 0 : nextHistoryOffset ?? 0
        let path = repository.path
        let all = historyAllBranches, remotes = historyIncludeRemotes, topo = historyTopoOrder
        let request = Task {
            try await GitService.historyPage(at: path, allBranches: all, includeRemotes: remotes,
                                             topoOrder: topo, search: query, offset: offset)
        }
        historyRequest = request
        do {
            let page = try await request.value
            guard generation == historyGeneration, query == historyFilter else { return }
            let fetched = page.commits
            let updatedCommits: [GitCommit]
            if reset {
                updatedCommits = fetched
            } else {
                let existing = Set(commits.map(\.hash))
                updatedCommits = commits + fetched.filter { !existing.contains($0.hash) }
            }

            let computed = await Task.detached(priority: .userInitiated) { () -> ([CommitGraphRow], Int) in
                let rows = CommitGraphLayout.build(commits: updatedCommits, filtered: !query.isEmpty)
                let maxLanes = max(2, rows.map(\.maxLaneCount).max() ?? 2)
                return (rows, maxLanes)
            }.value

            guard generation == historyGeneration, query == historyFilter else { return }
            loadedHistoryFilter = query
            nextHistoryOffset = page.nextOffset
            commits = updatedCommits
            graphRows = computed.0
            maxLanesOverall = computed.1
            hasMoreCommits = page.nextOffset != nil
            historyLoadedOnce = true

            if reset {
                if commits.isEmpty {
                    commitSelectTask?.cancel()
                    clearCommitFileSelection()
                }
                if preserveSelection {
                    if wasSelectingUncommitted && !changes.isEmpty {
                        selectUncommittedInHistory()
                    } else if let previousCommitHash,
                              let matching = commits.first(where: { $0.hash == previousCommitHash }) {
                        // Refresh commit metadata (e.g. moved branch/tag badges) without disrupting files/diff pane.
                        isSelectingUncommittedInHistory = false
                        selectedCommit = matching
                        if selectedCommitFiles.isEmpty {
                            selectCommit(matching)
                        }
                    } else if let first = commits.first {
                        selectCommit(first)
                    } else {
                        isSelectingUncommittedInHistory = false
                        selectedCommit = nil
                    }
                } else if !changes.isEmpty && wasSelectingUncommitted {
                    selectUncommittedInHistory()
                } else if let first = commits.first {
                    selectCommit(first)
                } else {
                    isSelectingUncommittedInHistory = false
                    selectedCommit = nil
                }
            }
        } catch {
            guard generation == historyGeneration, !request.isCancelled else { return }
            appStore?.showToast(L10n.t("加载历史失败：\(error.localizedDescription)", "Failed to load history: \(error.localizedDescription)"), isError: true)
        }
    }

    func selectUncommittedInHistory() {
        isSelectingUncommittedInHistory = true
        selectedCommit = nil
        commitSelectTask?.cancel()
        clearCommitFileSelection()
        if selectedFile == nil {
            autoSelectFirstFile()
        }
    }

    private func clearCommitFileSelection() {
        commitFileDiffTask?.cancel()
        isLoadingCommitDiff = false
        commitDiffError = nil
        selectedCommitFiles = []
        selectedCommitFilePath = nil
        selectedCommitDiffFiles = []
    }

    func selectCommit(_ commit: GitCommit) {
        isSelectingUncommittedInHistory = false
        selectedCommit = commit
        commitSelectTask?.cancel()
        clearCommitFileSelection()
        isLoadingCommitDiff = true
        commitSelectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let files = try await GitService.commitFiles(at: self.repository.path, hash: commit.hash)
                guard !Task.isCancelled else { return }
                self.selectedCommitFiles = files
                if let first = files.first {
                    self.selectCommitFile(first)
                } else {
                    self.isLoadingCommitDiff = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingCommitDiff = false
                self.commitDiffError = error.localizedDescription
            }
        }
    }

    func selectCommitFile(_ file: CommitFileStat) {
        guard let commit = selectedCommit else { return }
        commitFileDiffTask?.cancel()
        selectedCommitFilePath = file.path
        selectedCommitDiffFiles = []
        commitDiffError = nil
        isLoadingCommitDiff = true
        commitFileDiffTask = Task { [weak self] in
            guard let self else { return }
            do {
                let diff = try await GitService.commitFileDiff(
                    at: self.repository.path,
                    hash: commit.hash,
                    filePath: file.path,
                    oldPath: file.oldPath
                )
                guard !Task.isCancelled else { return }
                self.selectedCommitDiffFiles = diff
                self.isLoadingCommitDiff = false
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoadingCommitDiff = false
                self.commitDiffError = error.localizedDescription
            }
        }
    }

    func cherryPick(_ hash: String) async {
        await performAction("Cherry-pick") {
            try await GitService.cherryPick(at: self.repository.path, hash: hash)
            await self.loadHistory(reset: true)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func revertCommit(_ hash: String) async {
        await performAction("Revert") {
            try await GitService.revertCommit(at: self.repository.path, hash: hash)
            await self.loadHistory(reset: true)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func resetToCommit(_ hash: String, mode: String) async {
        await performAction("Reset (\(mode))") {
            try await GitService.resetToCommit(at: self.repository.path, hash: hash, mode: mode)
            await self.loadHistory(reset: true)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func copyToClipboard(_ text: String, label: String = L10n.t("已复制", "Copied")) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        appStore?.showToast(label)
    }

    // MARK: - Branches, Stashes, Tags, Remotes

    func loadBranchesAndMeta(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !force {
            if let metadataRequest { return await metadataRequest.value }
            if metaLoadedOnce { return }
        }
        // Explicit refreshes after mutations supersede pre-mutation reads.
        metadataRequest?.cancel()
        metaLoadedOnce = false
        let path = repository.path
        let request = Task {
            guard !Task.isCancelled else { return }
            async let b = GitService.branches(at: path)
            async let t = GitService.tags(at: path)
            async let s = GitService.stashes(at: path)
            async let r = GitService.remotes(at: path)
            async let w = loadWorktrees()
            let (newBranches, newTags, newStashes, newRemotes, worktreesLoaded) =
                await (try? b, try? t, try? s, try? r, w)
            guard !Task.isCancelled else { return }
            metadataRequest = nil
            guard path == repository.path else { return }

            if let newBranches, branches != newBranches { branches = newBranches }
            if let newTags, tags != newTags { tags = newTags }
            if let newRemotes, remotes != newRemotes { remotes = newRemotes }
            if let newStashes, stashes != newStashes {
                if let selectedStash, !newStashes.contains(selectedStash) {
                    self.selectedStash = nil
                    selectedStashDiffFiles = []
                }
                stashes = newStashes
            }
            metaLoadedOnce = worktreesLoaded && newBranches != nil && newTags != nil
                && newStashes != nil && newRemotes != nil
        }
        metadataRequest = request
        await request.value
    }

    // MARK: - Worktrees

    @discardableResult
    func loadWorktrees() async -> Bool {
        do {
            try await refreshWorktreeList()
            refreshWorktreeQuickStatuses()
            return true
        } catch {
            // Keep the last successful snapshot and retry on the next visit.
            return false
        }
    }

    private func refreshWorktreeList() async throws {
        let readAt = ContinuousClock.now
        let path = repository.path
        let list = try await GitService.worktrees(at: path)
        try Task.checkCancellation()
        guard repository.path == path else { throw CancellationError() }
        applyWorktreeList(list, readAt: readAt)
        appStore?.syncWorktrees(list, readAt: readAt, from: self)
    }

    func applyWorktreeList(_ list: [GitWorktree], readAt: ContinuousClock.Instant) {
        // A slow background read must never undo a newer menu or lock refresh.
        if let lastWorktreeRead, lastWorktreeRead >= readAt { return }
        lastWorktreeRead = readAt
        let currentPath = WorktreePathHelper.canonicalPath(repository.path)
        let previous = Dictionary(worktrees.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let updated = list.map { item in
            var entry = item
            entry.isCurrent = WorktreePathHelper.canonicalPath(item.path) == currentPath
            if let old = previous[item.path] {
                entry.dirtyCount = old.dirtyCount
                entry.aheadCount = old.aheadCount
                entry.behindCount = old.behindCount
            }
            return entry
        }
        if updated != worktrees { worktrees = updated }
    }

    func refreshedWorktree(_ worktree: GitWorktree) async throws -> GitWorktree {
        try await refreshWorktreeList()
        guard let entry = worktrees.first(where: { $0.path == worktree.path }) else {
            throw GitError.directoryNotFound(worktree.path)
        }
        return entry
    }

    private func refreshWorktreeQuickStatuses() {
        worktreeStatusTask?.cancel()
        let targets = worktrees
            .filter { !$0.isPrunable && !$0.isBare && $0.existsOnDisk }
            .map { (path: $0.path, canonical: WorktreePathHelper.canonicalPath($0.path)) }
        guard !targets.isEmpty else { return }

        worktreeStatusTask = Task { [weak self] in
            var results: [String: (dirtyCount: Int, ahead: Int, behind: Int)] = [:]
            await withTaskGroup(of: (String, (Int, Int, Int)?).self) { group in
                for target in targets {
                    group.addTask {
                        let status = await GitService.worktreeQuickStatus(at: target.path)
                        return (target.canonical, status)
                    }
                }
                for await (canonical, status) in group {
                    if let status {
                        results[canonical] = status
                    }
                }
            }
            guard !Task.isCancelled, let self else { return }
            var updated = self.worktrees
            var changed = false
            for idx in updated.indices {
                let key = WorktreePathHelper.canonicalPath(updated[idx].path)
                if let status = results[key] {
                    if updated[idx].dirtyCount != status.dirtyCount
                        || updated[idx].aheadCount != status.ahead
                        || updated[idx].behindCount != status.behind {
                        updated[idx].dirtyCount = status.dirtyCount
                        updated[idx].aheadCount = status.ahead
                        updated[idx].behindCount = status.behind
                        changed = true
                    }
                }
            }
            if changed {
                self.worktrees = updated
            }
        }
    }

    @discardableResult
    func createWorktree(destinationPath: String, mode: WorktreeBranchMode, openAfterCreate: Bool) async -> Bool {
        let executionPath = mainWorktree?.path ?? repository.path
        isBusy = true
        busyMessage = L10n.t("正在创建工作树...", "Creating worktree...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
            if !pendingWatcherKinds.isEmpty {
                Task { [weak self] in
                    await self?.drainPendingWatcherEvents()
                }
            }
        }
        do {
            try await GitService.addWorktree(at: executionPath, destinationPath: destinationPath, mode: mode)
            await loadBranchesAndMeta(force: true)
            if historyLoadedOnce {
                await loadHistory(reset: true, preserveSelection: true)
            }
            appStore?.showToast(L10n.t("已创建工作树", "Worktree created"))
            if openAfterCreate {
                let targetCanonical = WorktreePathHelper.canonicalPath(destinationPath)
                if let created = worktrees.first(where: { WorktreePathHelper.canonicalPath($0.path) == targetCanonical }) {
                    _ = await appStore?.openWorktree(created, from: repository, inNewWindow: false)
                }
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func removeWorktree(_ worktree: GitWorktree, force: Bool, deleteBranch: Bool) async {
        guard !worktree.isMain else {
            appStore?.showToast(L10n.t("无法移除主工作树", "Cannot remove the main worktree"), isError: true)
            return
        }
        let executionPath: String
        if worktree.isCurrent {
            guard let mainPath = mainWorktree?.path else {
                appStore?.showToast(L10n.t("未找到主工作树路径，无法安全移除当前工作树", "Main worktree path not found; cannot safely remove current worktree"), isError: true)
                return
            }
            executionPath = mainPath
        } else {
            executionPath = mainWorktree?.path ?? repository.path
        }

        isBusy = true
        busyMessage = L10n.t("正在移除工作树...", "Removing worktree...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
        }

        if worktree.isCurrent {
            stopWatching()
        }

        do {
            // Git requires unlocking (or double --force) before removing a locked worktree.
            if force && worktree.isLocked {
                try await GitService.unlockWorktree(at: executionPath, worktreePath: worktree.path)
            }
            try await GitService.removeWorktree(at: executionPath, worktreePath: worktree.path, force: force)
            appStore?.removeLinkedWorktreeRecord(atPath: worktree.path, fallbackMainPath: executionPath)

            var branchKeptWarning: String?
            if deleteBranch, let branch = worktree.branch, !branch.isEmpty {
                do {
                    try await GitService.deleteBranch(at: executionPath, name: branch, force: force)
                } catch {
                    branchKeptWarning = L10n.t(
                        "已移除工作树，但分支 \(branch) 未合并而保留",
                        "Worktree removed, but branch \(branch) was kept because it is unmerged"
                    )
                }
            }

            if worktree.isCurrent {
                await appStore?.refreshWorktreesIfCached(atPath: executionPath)
            } else {
                await loadBranchesAndMeta(force: true)
                if historyLoadedOnce {
                    await loadHistory(reset: true, preserveSelection: true)
                }
            }

            if let warning = branchKeptWarning {
                appStore?.showToast(warning, isError: false)
            } else {
                appStore?.showToast(L10n.t("已移除工作树", "Worktree removed"))
            }
        } catch {
            if worktree.isCurrent {
                startWatchingIfNeeded()
            }
            errorMessage = error.localizedDescription
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func lockWorktree(_ worktree: GitWorktree, reason: String?) async {
        await performAction(L10n.t("锁定工作树", "Lock worktree")) {
            try await self.setWorktreeLock(worktree, locked: true, reason: reason)
        }
    }

    func unlockWorktree(_ worktree: GitWorktree) async {
        await performAction(L10n.t("解锁工作树", "Unlock worktree")) {
            try await self.setWorktreeLock(worktree, locked: false)
        }
    }

    private func setWorktreeLock(_ worktree: GitWorktree, locked: Bool, reason: String? = nil) async throws {
        let current = try await refreshedWorktree(worktree)
        guard current.isLocked != locked else { return }
        let path = mainWorktree?.path ?? repository.path
        do {
            if locked {
                try await GitService.lockWorktree(at: path, worktreePath: current.path, reason: reason)
            } else {
                try await GitService.unlockWorktree(at: path, worktreePath: current.path)
            }
        } catch {
            // Another client may have completed the operation after the preflight.
            if let latest = try? await refreshedWorktree(current), latest.isLocked == locked { return }
            throw error
        }
        try await refreshWorktreeList()
    }

    func moveWorktree(_ worktree: GitWorktree, to newPath: String) async {
        guard !worktree.isMain else {
            appStore?.showToast(L10n.t("无法移动主工作树", "Cannot move the main worktree"), isError: true)
            return
        }
        let executionPath = mainWorktree?.path ?? repository.path
        await performAction(L10n.t("移动工作树", "Move worktree")) {
            try await GitService.moveWorktree(at: executionPath, fromPath: worktree.path, toPath: newPath)
            self.appStore?.updateWorktreePath(from: worktree.path, to: newPath)
            await self.loadBranchesAndMeta(force: true)
            await self.appStore?.refreshWorktreesIfCached(atPath: executionPath)
        }
    }

    func pruneWorktrees() async {
        let executionPath = mainWorktree?.path ?? repository.path
        let prunablePaths = worktrees.filter(\.isPrunable).map(\.path)
        await performAction(L10n.t("清理失效工作树", "Prune worktrees")) {
            try await GitService.pruneWorktrees(at: executionPath)
            for path in prunablePaths {
                self.appStore?.removeLinkedWorktreeRecord(atPath: path, fallbackMainPath: executionPath)
            }
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func checkoutBranch(_ branch: GitBranch) async {
        guard !isBusy else { return }
        await performAction(L10n.t("切换至 \(branch.name)", "Checkout \(branch.name)"), successMessage: { status in
            let matches = branch.isRemote
                ? status.upstream == branch.name || status.upstream == branch.shortName
                : status.currentBranch == branch.shortName
            guard !status.isMissing, !status.isDetachedHead, matches else {
                throw GitService.BranchCheckoutError.unverified(branch)
            }
            return L10n.t("已切换至本地分支 \(status.currentBranch)", "Switched to local branch \(status.currentBranch)")
        }) {
            try await GitService.checkoutBranch(at: self.repository.path, branch: branch)
            await self.refreshBranchViews()
        }
    }

    func checkoutCommit(_ hash: String) async {
        guard !isBusy else { return }
        await performAction(L10n.t("检出提交 \(hash.prefix(8))（游离 HEAD）", "Checkout commit \(hash.prefix(8)) (Detached HEAD)")) {
            try await GitService.checkoutCommit(at: self.repository.path, hash: hash)
            await self.refreshBranchViews()
        }
    }

    private func refreshBranchViews() async {
        await loadBranchesAndMeta(force: true)
        if historyLoadedOnce { await loadHistory(reset: true) }
    }

    func createBranch(name: String, startPoint: String?, checkout: Bool) async {
        await performAction(L10n.t("创建分支 \(name)", "Create branch \(name)")) {
            try await GitService.createBranch(at: self.repository.path, name: name, startPoint: startPoint, checkout: checkout)
            await self.loadBranchesAndMeta(force: true)
            if self.historyLoadedOnce { await self.loadHistory(reset: true) }
        }
    }

    func requestBranchDeletion(_ request: BranchDeletionPlan.Request) async {
        guard !isBusy, !preparingBranchDeletion, pendingBranchDeletion == nil else { return }
        preparingBranchDeletion = true
        defer { preparingBranchDeletion = false }
        do {
            let plan = try await GitService.branchDeletionPlan(at: repository.path, for: request)
            guard !Task.isCancelled, !isBusy, plan.path == repository.path else { return }
            guard !plan.names.isEmpty else {
                appStore?.showToast(L10n.t("没有可清理的已合并分支", "No merged branches to clean up"))
                return
            }
            pendingBranchDeletion = plan
        } catch {
            appStore?.showToast(error.localizedDescription, isError: true)
        }
    }

    func confirmBranchDeletion(_ plan: BranchDeletionPlan, scope: BranchDeletionPlan.Scope) async {
        guard pendingBranchDeletion?.id == plan.id, !isBusy, repository.path == plan.path,
              let name = plan.names.first, scope == .local || plan.remoteName != nil else { return }
        pendingBranchDeletion = nil
        let label: String
        if plan.isCleanup {
            label = L10n.t("清理 \(plan.names.count) 个已合并的本地分支", "Clean up \(plan.names.count) merged local branches")
        } else if scope == .localAndRemote, let remote = plan.remoteName {
            label = L10n.t("删除本地分支 \(name) 和远程分支 \(remote)", "Delete local branch \(name) and remote branch \(remote)")
        } else {
            label = L10n.t("删除本地分支 \(name)", "Delete local branch \(name)")
        }
        await performAction(label) {
            do {
                try await GitService.deleteBranches(plan, scope: scope)
            } catch {
                // A remote deletion or part of a batch may have succeeded before a later failure.
                await self.refreshBranchViews()
                throw error
            }
            await self.refreshBranchViews()
        }
    }

    func mergeBranch(_ name: String) async {
        await performAction(L10n.t("合并分支 \(name)", "Merge branch \(name)")) {
            try await GitService.mergeBranch(at: self.repository.path, name: name)
            await self.refreshBranchViews()
        }
    }

    func saveStash(message: String, includeUntracked: Bool) async {
        await performAction(L10n.t("保存贮藏", "Save stash")) {
            try await GitService.saveStash(at: self.repository.path, message: message, includeUntracked: includeUntracked)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func selectStash(_ stash: GitStash) async {
        selectedStash = stash
        selectedStashDiffFiles = []
        let files = try? await GitService.stashDiff(at: repository.path, ref: stash.ref)
        guard !Task.isCancelled, selectedStash == stash else { return }
        selectedStashDiffFiles = files ?? []
    }

    func applyStash(_ stash: GitStash) async {
        await performAction(L10n.t("应用贮藏", "Apply stash")) {
            try await GitService.applyStash(at: self.repository.path, ref: stash.ref)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func popStash(_ stash: GitStash) async {
        await performAction(L10n.t("弹出贮藏", "Pop stash")) {
            try await GitService.popStash(at: self.repository.path, ref: stash.ref)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func dropStash(_ stash: GitStash) async {
        await performAction(L10n.t("删除贮藏", "Drop stash")) {
            try await GitService.dropStash(at: self.repository.path, ref: stash.ref)
            await self.loadBranchesAndMeta(force: true)
        }
    }

    func createTag(name: String, target: String?, message: String?) async {
        await performAction(L10n.t("创建标签 \(name)", "Create tag \(name)")) {
            try await GitService.createTag(at: self.repository.path, name: name, target: target, message: message)
            await self.loadBranchesAndMeta(force: true)
            if self.historyLoadedOnce { await self.loadHistory(reset: true) }
        }
    }

    func deleteTag(_ name: String) async {
        await performAction(L10n.t("删除标签 \(name)", "Delete tag \(name)")) {
            try await GitService.deleteTag(at: self.repository.path, name: name)
            await self.loadBranchesAndMeta(force: true)
            if self.historyLoadedOnce { await self.loadHistory(reset: true) }
        }
    }

    func pushTag(_ name: String) async {
        await performAction(L10n.t("推送标签 \(name)", "Push tag \(name)")) {
            try await GitService.pushTag(at: self.repository.path, name: name)
        }
    }

    // MARK: - Single-Repo Stats

    func loadStats(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let statsRequest { return await statsRequest.value }
        if !force && repoStats != nil { return }
        let repo = repository
        let request = Task {
            guard !Task.isCancelled else { return }
            let snapshot = await StatsService.loadSingleRepoStats(for: repo)
            guard !Task.isCancelled else { return }
            statsRequest = nil
            if repository.path == repo.path { repoStats = snapshot }
        }
        statsRequest = request
        await request.value
    }
}
