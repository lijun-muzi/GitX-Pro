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
    private(set) var changes: [GitFileChange] = []
    private var fileLists: WorkspaceFileLists?
    @ObservationIgnored private var lastStatusRead: ContinuousClock.Instant?
    var fileFilterText: String = "" {
        didSet { if fileFilterText != oldValue { applyFileFilter() } }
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
    var allStagedTreeRows: [FlatFileTreeRow] { fileLists?.stagedTree ?? [] }
    var allUnstagedTreeRows: [FlatFileTreeRow] { fileLists?.unstagedTree ?? [] }
    var hasStagedChanges: Bool { fileLists?.staged.isEmpty == false }

    // Changelists (file-level IDEA-style grouping)
    var changeListState: RepoChangeListState = .initialDefault()
    private(set) var changeListSections: [ChangeListSection] = []
    var allUnversionedFiles: [GitFileChange] { fileLists?.unversioned ?? [] }
    private(set) var unversionedFiles: [GitFileChange] = []
    private(set) var unversionedTreeRows: [FlatFileTreeRow] = []
    var allUnversionedTreeRows: [FlatFileTreeRow] { fileLists?.unversionedTree ?? [] }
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
    var activeConflictFile: ParsedConflictFile? = nil {
        didSet {
            if activeConflictFile == nil {
                inlineSource = nil
                inlineConflictChanged = false
                inlineEncodingUnsupported = false
            }
        }
    }
    @ObservationIgnored private var inlineSource: MergeReviewSource?
    private(set) var inlineConflictChanged = false
    private(set) var inlineEncodingUnsupported = false
    var isLoadingConflict: Bool = false

    private(set) var conflictedFiles: [GitFileChange] = []
    var hasConflicts: Bool { !conflictedFiles.isEmpty }
    var hasActiveOperationOrConflicts: Bool { operationInProgress != nil || hasConflicts }

    // Resolve-undo entries are scoped to a particular worktree and MERGE_HEAD.
    // Never inject them into changes, stagedFiles, or the Continue guard.
    private struct ResolvedMerge: Equatable {
        let scope: MergeReviewState.Scope
        let paths: Set<String>
        let refreshFailed: Bool
    }
    private var resolvedMerge: ResolvedMerge?

    var mergeReviewState: MergeReviewState {
        let merge = operationInProgress?.kind == .merge && !statusSummary.isMissing &&
            resolvedMerge?.scope.repositoryID == repository.id &&
            resolvedMerge?.scope.head == statusSummary.lastCommitHash &&
            resolvedMerge?.scope.repoPath.utf8.elementsEqual(repository.path.utf8) == true ? resolvedMerge : nil
        let scope = MergeReviewState.Scope(repositoryID: repository.id, repoPath: repository.path,
                                           head: statusSummary.lastCommitHash, operation: operationInProgress?.kind,
                                           mergeHead: merge?.scope.mergeHead)
        return MergeReviewState(scope: scope, conflicts: statusSummary.isMissing ? [] : conflictedFiles,
                                resolvedPaths: merge?.paths ?? [], refreshFailed: merge?.refreshFailed == true)
    }

    var hasReviewableConflicts: Bool {
        hasConflicts || !mergeReviewState.resolvedPaths.isEmpty || mergeReviewState.refreshFailed
    }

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
    struct PendingPush: Identifiable, Sendable {
        let id = UUID()
        let choice: BranchPush
        let afterCommit: Bool
    }

    private(set) var pendingPush: PendingPush?
    private var preparingPush = false
    var showCreateBranchSheet: Bool = false
    var branchStartPoint: String?
    var pendingBranchRename: GitBranch?
    private var branchRenamePath: String?
    private var branchRenameRecovery: BranchRenameRecoveryError?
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
    private(set) var statsRevision = 0
    @ObservationIgnored private var loadedStatsRevision: Int?
    private var lastKnownRefsFingerprint: String? {
        didSet {
            guard let oldValue, oldValue != lastKnownRefsFingerprint else { return }
            // Keep the last chart visible while the new one is computed. A
            // hidden stats pane waits until its next visit to start any work.
            statsRevision += 1
            statsRequest?.cancel()
            statsRequest = nil
        }
    }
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
        let previousHead = statusSummary.lastCommitHash
        let previousBranch = statusSummary.currentBranch
        defer { if !Task.isCancelled { lastAutoSyncAt = Date() } }
        await refreshStatusAndChanges()
        guard !Task.isCancelled, !statusSummary.isMissing else { return }

        // A filtered or all-branches log need not start with the current HEAD.
        let headChanged = statusSummary.lastCommitHash != previousHead || statusSummary.currentBranch != previousBranch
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

        if historyLoadedOnce || isLoadingHistory || selectedTab == .history {
            await loadHistory(reset: true, preserveSelection: true)
        }
        await loadBranchesAndMeta(force: true, usingWorkspaceStatus: true)
    }

    func stopFileWatcher() {
        watcher?.stop()
        watcher = nil
        pendingWatcherKinds = []
    }

    func stopWatching() {
        stopFileWatcher()
        lastStatusRead = .now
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

    private(set) var modifiedChangesCount = 0
    private(set) var addedChangesCount = 0
    private(set) var deletedChangesCount = 0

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

    private var treeConfiguration: Set<String>? {
        useTreeView ? collapsedTreeDirectories : nil
    }

    private func applyFileFilter() {
        guard let fileLists else { return }
        let filter = WorkspaceFileFilter(fileFilterText, changes: changes)
        stagedFiles = filter.files(fileLists.staged)
        unstagedFiles = filter.files(fileLists.unstaged)
        stagedTreeRows = filter.rows(fileLists.stagedTree)
        unstagedTreeRows = filter.rows(fileLists.unstagedTree)
        changeListSections = filter.sections(fileLists.sections)
        unversionedFiles = filter.files(fileLists.unversioned)
        unversionedTreeRows = filter.rows(fileLists.unversionedTree)
    }

    private func rebuildTreeLists() {
        fileLists = WorkspaceFileLists(changes: changes, state: changeListState, collapsed: treeConfiguration)
        applyFileFilter()
    }

    private func rebuildChangeListSectionsOnly() {
        fileLists = WorkspaceFileLists(changes: changes, state: changeListState, collapsed: treeConfiguration,
                                       reusingStaging: fileLists)
        applyFileFilter()
    }

    private func applyChanges(_ files: [GitFileChange], state: RepoChangeListState, lists: WorkspaceFileLists) {
        changes = files
        conflictedFiles = files.filter(\.isConflicted)
        modifiedChangesCount = files.count {
            !$0.isUntracked && $0.indexKind != .added && $0.workTreeKind != .deleted && $0.indexKind != .deleted
        }
        addedChangesCount = files.count { $0.isUntracked || $0.indexKind == .added }
        deletedChangesCount = files.count { $0.workTreeKind == .deleted || $0.indexKind == .deleted }
        if changeListState != state {
            changeListState = state
            persistChangeListState()
        }

        let paths = Set(files.lazy.map(\.path))
        manuallyUncheckedPaths.formIntersection(paths)
        var selected = selectedCommitPaths.intersection(paths)
        for list in state.lists where list.isExcludedFromCommit {
            selected.subtract(list.filePaths)
        }
        if let active = state.lists.first(where: \.isActive), !active.isExcludedFromCommit {
            for path in active.filePaths where paths.contains(path) && !knownActiveChangePaths.contains(path)
                && !manuallyUncheckedPaths.contains(path) {
                selected.insert(path)
            }
        }
        selectedCommitPaths = selected
        knownActiveChangePaths = paths
        fileLists = lists
        applyFileFilter()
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
            async let metadata: Void = loadBranchesAndMeta(usingWorkspaceStatus: true)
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

    func refreshAll(preserveHistorySelection: Bool = false) async {
        let tab = selectedTab
        let path = repository.path
        await refreshStatusAndChanges()
        guard !Task.isCancelled, path == repository.path else { return }
        async let metadata: Void = loadBranchesAndMeta(force: true, usingWorkspaceStatus: true)
        var refsChanged = false
        if !statusSummary.isMissing {
            let fingerprint = await GitService.refsFingerprint(at: path, currentBranch: statusSummary.currentBranch)
            guard !Task.isCancelled, path == repository.path else { return }
            refsChanged = fingerprint != lastKnownRefsFingerprint
            lastKnownRefsFingerprint = fingerprint
        }
        // Don't mark new refs as seen while a previously visited history pane
        // still contains the old graph. Preserve the user's selection off-tab.
        if tab == .history || (refsChanged && (historyLoadedOnce || isLoadingHistory)) {
            await loadHistory(reset: true, preserveSelection: preserveHistorySelection || tab != .history)
        }
        if tab == .stats { await loadStats(force: true) }
        if tab == .changes { await diffLoadTask?.value }
        await metadata
        if !Task.isCancelled { lastAutoSyncAt = Date() }
    }

    nonisolated private static func reviewOperation(
        at path: String, discover: @Sendable (String) async throws -> [String]
    ) async -> (GitOperationInProgress?, MergeReviewFile?, Set<String>?) {
        let operation = GitService.operationInProgress(at: path)
        guard operation?.kind == .merge, let dir = GitService.resolveGitDirectory(at: path),
              let marker = try? MergeReviewFile(repo: dir, path: "MERGE_HEAD") else { return (operation, nil, nil) }
        let paths = try? await discover(path)
        guard (try? MergeReviewFile(repo: dir, path: "MERGE_HEAD")) == marker else {
            return (GitService.operationInProgress(at: path), nil, nil)
        }
        return (operation, marker, paths.map { Set($0) })
    }

    func refreshStatusAndChanges(
        discoverResolved: @escaping @Sendable (String) async throws -> [String] = {
            try await MergeReviewSnapshot.resolvedPaths(repoPath: $0)
        }
    ) async {
        let readAt = ContinuousClock.now
        let path = repository.path
        async let operation = Self.reviewOperation(at: path, discover: discoverResolved)
        let snapshot = await GitService.workspaceSnapshot(at: path)
        let (currentOperation, marker, paths) = await operation
        guard !Task.isCancelled, path.utf8.elementsEqual(repository.path.utf8), lastStatusRead.map({ $0 < readAt }) ?? true else { return }

        // Compute the entire unfiltered tree off the main actor. A search or a
        // selection made while this runs is applied to the finished snapshot.
        if !snapshot.summary.isMissing, !hasLoadedInitial || changes != snapshot.changes {
            let files = snapshot.changes
            while true {
                let state = changeListState
                let collapsed = treeConfiguration
                let (next, lists) = await Task.detached(priority: .userInitiated) {
                    let next = ChangeListReconciler.reconcile(state: state, currentChanges: files)
                    return (next, WorkspaceFileLists(changes: files, state: next, collapsed: collapsed))
                }.value
                guard !Task.isCancelled, path.utf8.elementsEqual(repository.path.utf8), lastStatusRead.map({ $0 < readAt }) ?? true else { return }
                // A folder toggle or changelist edit must never be rolled back by an older read.
                guard state == changeListState, collapsed == treeConfiguration else { continue }
                applyChanges(files, state: next, lists: lists)
                break
            }
        }

        lastStatusRead = readAt
        let merge = marker.flatMap { marker -> ResolvedMerge? in
            guard !snapshot.summary.isMissing else { return nil }
            let scope = MergeReviewState.Scope(repositoryID: repository.id, repoPath: path,
                                                head: snapshot.summary.lastCommitHash, operation: .merge, mergeHead: marker)
            // A busy index or failed Git read does not revoke unrelated drafts.
            // Only reuse candidates from this exact merge, never after abort/restart.
            let previous = resolvedMerge?.scope == scope ? resolvedMerge?.paths : nil
            let candidates = (paths ?? previous ?? []).subtracting(conflictedFiles.map(\.path))
            return ResolvedMerge(scope: scope, paths: candidates, refreshFailed: paths == nil)
        }
        if resolvedMerge != merge { resolvedMerge = merge }
        if statusSummary != snapshot.summary { statusSummary = snapshot.summary }
        appStore?.applyStatus(snapshot.summary, for: repository, readAt: readAt)
        guard !snapshot.summary.isMissing else {
            refreshSelectedDiff()
            return
        }
        if operationInProgress != currentOperation { operationInProgress = currentOperation }
        updateCurrentWorktreeStatus()

        if let sel = selectedFile {
            // A watcher can observe an external resolution while a sheet is up.
            // Keep the in-place draft for copying until an explicit reload or selection.
            if sel.isConflicted, let draft = activeConflictFile, draft.path == sel.path, draft.hasAnySelection,
               !snapshot.changes.contains(where: { $0.path == sel.path && $0.isConflicted }) {
                inlineConflictChanged = true
                return
            }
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
            isLoadingConflict = false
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
            let result = await Self.readInlineConflict(repo: repoPath, file: file)
            guard !Task.isCancelled, let self, self.repository.path == repoPath,
                  self.selectedFile?.path == filePath else { return }
            self.inlineSource = result.source
            self.inlineConflictChanged = false
            self.inlineEncodingUnsupported = result.unsupportedEncoding
            self.activeConflictFile = result.parsed
            self.isLoadingConflict = false
        }
    }

    // Read the worktree bytes and the unmerged entries together. Loading the
    // side blobs and aligning blocks is only necessary in Conflict Details.
    private nonisolated static func readInlineConflict(repo: String, file: GitFileChange) async
        -> (parsed: ParsedConflictFile, source: MergeReviewSource?, unsupportedEncoding: Bool) {
        func placeholder(binary: Bool = false, exists: Bool = true) -> ParsedConflictFile {
            ParsedConflictFile(path: file.path, lineEnding: "\n", hasTrailingNewline: false,
                               isBinary: binary, existsOnDisk: exists, segments: [])
        }
        let url = URL(fileURLWithPath: repo).appendingPathComponent(file.path)
        if file.conflictKind?.isDeleteModify == true {
            return (placeholder(exists: FileManager.default.fileExists(atPath: url.path)), nil, false)
        }
        let source = try? await MergeReviewSource(repoPath: repo, path: file.path, runner: .shared, forInlineEditor: true)
        guard !Task.isCancelled,
              let data = source?.original.bytes ?? (try? MergeReviewFile(repo: repo, path: file.path, read: .inline).bytes) else {
            return (placeholder(exists: false), nil, false)
        }
        if data.prefix(4096).contains(0) { return (placeholder(binary: true), nil, false) }
        // A replacement character in *any* segment would corrupt the file on save.
        // Keep only the path for external resolution, never a writable snapshot.
        guard let text = String(data: data, encoding: .utf8) else {
            return (placeholder(), nil, true)
        }
        return (ConflictParser.parse(text: text, path: file.path), source, false)
    }

    func reloadInlineConflict(_ file: GitFileChange) {
        if inlineConflictChanged {
            activeConflictFile = nil
            Task { await refreshStatusAndChanges() }
        } else {
            loadConflictFile(for: file, force: true)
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
        guard !isBusy, !isLoadingConflict, let conflictFile = activeConflictFile else { return }
        guard !inlineEncodingUnsupported else {
            errorMessage = L10n.t("无法按 UTF-8 无损读取文件。请在外部编辑器中解决冲突后再标记为已解决。",
                                  "This file is not valid UTF-8. Resolve it in an external editor, then mark it as resolved.")
            return
        }
        guard !inlineConflictChanged, let source = inlineSource,
              source.git.repo.utf8.elementsEqual(repository.path.utf8),
              source.git.path.utf8.elementsEqual(conflictFile.path.utf8),
              selectedFile?.path == conflictFile.path, conflictedFiles.contains(where: { $0.path == conflictFile.path }) else {
            inlineConflictChanged = true
            errorMessage = MergeReviewError.changed.localizedDescription
            return
        }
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
            // The inline renderer already restored its original line endings.
            try await source.save(Data(rendered.utf8))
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
            if let issue = error as? MergeReviewError, issue == .changed || issue == .interrupted {
                inlineConflictChanged = true
            }
            errorMessage = error.localizedDescription
        }
    }

    /// Stage just the reviewed file. A different file may still have in-place
    /// choices, so don't change the workspace selection to advance the sheet.
    func saveMergeReview(_ snapshot: MergeReviewSnapshot, result: String, repoPath: String) async throws -> [GitFileChange] {
        let path = snapshot.parsed.path
        guard !isBusy, !statusSummary.isMissing, repository.path.utf8.elementsEqual(repoPath.utf8) else {
            throw MergeReviewIssue.fileChanged
        }
        if let staged = snapshot.stagedResult {
            guard mergeReviewState.canReopen(path), !result.utf8.elementsEqual(staged.utf8) else {
                throw MergeReviewIssue.fileChanged
            }
        } else if !conflictedFiles.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) {
            throw MergeReviewIssue.fileChanged
        }
        isBusy = true
        busyMessage = L10n.t("正在保存并暂存当前文件…", "Saving and staging this file…")
        defer {
            isBusy = false
            busyMessage = ""
        }

        do {
            try await snapshot.saveAndStage(result: result)
        } catch {
            if activeConflictFile?.path == path, activeConflictFile?.hasAnySelection == true,
               let issue = error as? MergeReviewError, issue == .changed || issue == .interrupted {
                inlineConflictChanged = true
            }
            throw error
        }
        guard repository.path.utf8.elementsEqual(repoPath.utf8) else { return [] }
        if snapshot.stagedResult == nil, activeConflictFile?.path == path {
            conflictLoadTask?.cancel()
            activeConflictFile = nil
            isLoadingConflict = false
        }
        await refreshStatusAndChanges()
        guard repository.path.utf8.elementsEqual(repoPath.utf8) else { return [] }
        lastAutoSyncAt = Date()
        if snapshot.stagedResult == nil, !hasConflicts {
            prefillOperationCommitMessageIfEmpty()
            appStore?.showToast(L10n.t("全部冲突已解决并暂存，请检查后继续。", "All conflicts are staged. Review before continuing."))
        }
        return conflictedFiles
    }

    func markConflictedFileResolved(_ file: GitFileChange) async {
        guard !isBusy, !isLoadingConflict else { return }
        let repo = repository.path
        isBusy = true
        busyMessage = L10n.t("正在标记为已解决...", "Marking as resolved...")
        errorMessage = nil
        defer {
            isBusy = false
            busyMessage = ""
        }

        // This is a read-only marker check, including for non-UTF-8 files.
        // Stage the external editor's file directly; never render the check back to disk.
        let (exists, count) = await Task.detached(priority: .userInitiated) {
            let onDisk = ConflictParser.loadFromDisk(repoPath: repo, filePath: file.path)
            return (onDisk.existsOnDisk, onDisk.totalConflictCount)
        }.value
        guard repository.path == repo, selectedFile?.path == file.path else { return }
        if count > 0 {
            appStore?.showToast(
                L10n.t("文件中仍有 \(count) 处冲突标记，请先解决后再标记", "\(count) conflict marker(s) remain in this file"),
                isError: true
            )
            loadConflictFile(for: file, force: true)
            return
        }
        do {
            if exists {
                try await GitService.stageFile(at: repo, filePath: file.path)
            } else if inlineEncodingUnsupported {
                throw MergeReviewError.changed
            } else {
                try await GitService.resolveConflictByDeleting(at: repo, filePath: file.path)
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
        }
    }

    func abortCurrentOperation() async {
        guard let op = operationInProgress, !isBusy else { return }
        // Conflicts predate the abort. Redirecting to them on failure would
        // hide Git's actual error and reload the user's current choices.
        await performAction(op.kind.abortTitle(in: L10n.current), redirectToConflicts: false) {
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
        onFailure: ((String) -> Void)? = nil,
        redirectToConflicts: Bool = true,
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
            if redirectToConflicts && hasConflicts {
                selectedTab = .changes
                selectFirstConflictedFile()
                errorMessage = nil
                appStore?.showToast(
                    L10n.t(
                        "检测到 \(conflictedFiles.count) 个冲突文件，请在右侧解决冲突",
                        "Detected \(conflictedFiles.count) conflicted file(s); resolve them on the right"
                    )
                )
            } else if let onFailure {
                // A sheet that stays open owns its error instead of the workspace behind it.
                onFailure(error.localizedDescription)
            } else {
                errorMessage = error.localizedDescription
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
        guard canCommit, !preparingPush, pendingPush == nil else { return }
        let path = repository.path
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
                    at: path,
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
                try await GitService.commit(at: path, message: fullMessage, amend: amend)
            }
            commitSummary = ""
            commitBody = ""
            isAmend = false
            var choice: BranchPush?
            if shouldPush {
                busyMessage = L10n.t("正在推送...", "Pushing...")
                do {
                    let plan = try await GitService.pushPlan(at: path)
                    guard repository.path == path else { throw GitService.PushError.changed }
                    if plan.needsChoice {
                        choice = plan
                    } else {
                        try await GitService.push(at: path, choice: plan)
                        appStore?.showToast(plan.onlySubmodules
                            ? L10n.t("本地提交成功。已按配置仅处理子模块，主仓库未推送。",
                                     "Committed locally. Submodules only. The parent repository was not pushed.")
                            : L10n.t("已提交并推送到远端", "Committed and pushed to remote"))
                    }
                } catch {
                    // The commit is already durable. Refresh it even if the push failed.
                    errorMessage = committedPushFailure(error.localizedDescription)
                }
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
            if let choice, repository.path == path {
                pendingPush = PendingPush(choice: choice, afterCommit: true)
            }
        } catch {
            errorMessage = error.localizedDescription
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
        guard !isBusy, !preparingPush, pendingPush == nil else { return }
        let path = repository.path
        if tags {
            await runPush(forceWithLease: forceWithLease, afterCommit: false) {
                try await GitService.push(at: path, tags: true, forceWithLease: forceWithLease)
            }
            return
        }
        preparingPush = true
        defer { preparingPush = false }
        do {
            let plan = try await GitService.pushPlan(at: path, forceWithLease: forceWithLease)
            guard !Task.isCancelled, !isBusy, repository.path == path else { return }
            if plan.needsChoice {
                errorMessage = nil
                pendingPush = PendingPush(choice: plan, afterCommit: false)
                return
            }
            await runPush(forceWithLease: forceWithLease, afterCommit: false, onlySubmodules: plan.onlySubmodules) {
                try await GitService.push(at: path, choice: plan)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelPush(_ request: PendingPush) {
        guard pendingPush?.id == request.id else { return }
        pendingPush = nil
        if request.afterCommit {
            appStore?.showToast(L10n.t("本地提交成功，已取消推送", "Committed locally. Push cancelled."))
        }
    }

    func confirmPush(_ request: PendingPush, target: BranchPush.Target) async {
        guard !isBusy, pendingPush?.id == request.id else { return }
        pendingPush = nil
        let choice = request.choice
        guard repository.path == choice.path else {
            let reason = GitService.PushError.changed.localizedDescription
            errorMessage = request.afterCommit ? committedPushFailure(reason) : reason
            return
        }
        await runPush(forceWithLease: choice.forceWithLease && target == .upstream, afterCommit: request.afterCommit) {
            try await GitService.push(at: self.repository.path, choice: choice, target: target)
        }
    }

    private func committedPushFailure(_ reason: String) -> String {
        L10n.t("本地提交成功，推送失败。\n\(reason)", "Committed locally. Push failed.\n\(reason)")
    }

    private func runPush(forceWithLease: Bool, afterCommit: Bool, onlySubmodules: Bool = false,
                         operation: @escaping () async throws -> Void) async {
        let label = forceWithLease ? L10n.t("强推 (with-lease)", "Force push (with-lease)") : L10n.t("推送", "Push")
        await performAction(label, successMessage: { _ in
            if onlySubmodules {
                return L10n.t("已按配置仅处理子模块，主仓库未推送。", "Submodules only. The parent repository was not pushed.")
            }
            return afterCommit ? L10n.t("已提交并推送到远端", "Committed and pushed to remote") : L10n.t("\(label)完成", "\(label) completed")
        }, onFailure: { reason in
            self.errorMessage = afterCommit ? self.committedPushFailure(reason) : reason
        }) {
            try await operation()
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

    func loadBranchesAndMeta(force: Bool = false, usingWorkspaceStatus: Bool = false) async {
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
            async let w = loadWorktrees(usingWorkspaceStatus: usingWorkspaceStatus)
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
    func loadWorktrees(usingWorkspaceStatus: Bool = false) async -> Bool {
        do {
            try await refreshWorktreeList()
            if usingWorkspaceStatus { updateCurrentWorktreeStatus() }
            refreshWorktreeQuickStatuses(includeCurrent: !usingWorkspaceStatus)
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

    // Either half of initial loading can finish first. Use the same porcelain
    // read for both views, counting a partially staged path just once.
    private func updateCurrentWorktreeStatus() {
        guard lastStatusRead != nil, !statusSummary.isMissing,
              let index = worktrees.firstIndex(where: { $0.isCurrent && !$0.isPrunable && !$0.isBare && $0.existsOnDisk })
        else { return }
        var item = worktrees[index]
        item.dirtyCount = changes.count
        item.aheadCount = statusSummary.aheadCount
        item.behindCount = statusSummary.behindCount
        if item != worktrees[index] { worktrees[index] = item }
    }

    private func refreshWorktreeQuickStatuses(includeCurrent: Bool) {
        worktreeStatusTask?.cancel()
        let targets = worktrees.filter {
            (includeCurrent || !$0.isCurrent) && !$0.isPrunable && !$0.isBare && $0.existsOnDisk
        }.map(\.path)
        guard !targets.isEmpty else { return }

        let readAt = ContinuousClock.now
        worktreeStatusTask = Task(priority: .utility) { [weak self] in
            typealias Counts = (dirtyCount: Int, ahead: Int, behind: Int)
            var results: [String: Counts] = [:]
            await withTaskGroup(of: (String, Counts?).self) { group in
                var remaining = targets.makeIterator()
                func enqueueNext() {
                    guard !group.isCancelled, let path = remaining.next() else { return }
                    group.addTask {
                        (path, await GitService.worktreeQuickStatus(at: path))
                    }
                }
                for _ in 0..<min(3, targets.count) { enqueueNext() }
                for await (path, status) in group {
                    if let status { results[path] = status }
                    enqueueNext()
                }
            }
            guard !Task.isCancelled, let self else { return }
            var updated = self.worktrees
            for idx in updated.indices {
                guard let status = results[updated[idx].path] else { continue }
                if updated[idx].isCurrent, let latest = self.lastStatusRead, latest > readAt { continue }
                updated[idx].dirtyCount = status.dirtyCount
                updated[idx].aheadCount = status.ahead
                updated[idx].behindCount = status.behind
            }
            if self.worktrees != updated { self.worktrees = updated }
        }
    }

    func createWorktree(destinationPath: String, mode: WorktreeBranchMode, openAfterCreate: Bool) async throws {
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

    func requestBranchRename(_ branch: GitBranch) {
        guard !isBusy, pendingBranchRename == nil, !branch.isRemote,
              !worktrees.contains(where: { !$0.isCurrent && $0.branch == branch.shortName }) else { return }
        branchRenamePath = repository.path
        branchRenameRecovery = nil
        pendingBranchRename = branch
    }

    func branchRenameRemotePlan(for branch: GitBranch) async throws -> BranchRenameRemotePlan? {
        let path = repository.path
        guard pendingBranchRename == branch, branchRenamePath == path else { throw GitService.BranchRenameError.changed }
        let plan = try await GitService.branchRenameRemotePlan(at: path, for: branch)
        guard repository.path == path, pendingBranchRename == branch else { throw GitService.BranchRenameError.changed }
        return plan
    }

    func renameBranch(_ branch: GitBranch, to newName: String,
                      syncRemote: BranchRenameRemotePlan? = nil) async throws {
        guard !isBusy else { throw GitService.BranchRenameError.busy }
        if let branchRenameRecovery { throw branchRenameRecovery }
        let path = repository.path
        guard pendingBranchRename == branch, branchRenamePath == path else {
            throw GitService.BranchRenameError.changed
        }
        isBusy = true
        busyMessage = L10n.t("正在重命名分支…", "Renaming branch…")
        defer {
            isBusy = false
            busyMessage = ""
            if !pendingWatcherKinds.isEmpty {
                Task { [weak self] in await self?.drainPendingWatcherEvents() }
            }
        }
        do {
            try await GitService.renameBranch(at: path, branch: branch, to: newName, syncRemote: syncRemote)
        } catch let recovery as BranchRenameRecoveryError {
            branchRenameRecovery = recovery
            // A cancelled transport may already have changed refs. Re-read outside the cancelled task.
            await Task {
                guard repository.path == path else { return }
                await refreshAll(preserveHistorySelection: true)
                guard repository.path == path else { return }
                if branch.isCurrent && statusSummary.currentBranch == newName {
                    appStore?.branchRenamed(branch, to: newName, in: self)
                } else {
                    appStore?.sharedBranchesChanged(in: self)
                }
            }.value
            throw recovery
        } catch {
            // The sheet owns the error. A failed Git command can still have moved a ref.
            if repository.path == path { await performExternalSync(includeGitMetadata: true) }
            throw error
        }
        if repository.path == path { await refreshAll(preserveHistorySelection: true) }
        if pendingBranchRename == branch { pendingBranchRename = nil }
        guard repository.path == path else { return }
        appStore?.branchRenamed(branch, to: newName, in: self)
        appStore?.showToast(L10n.t("分支已重命名为 \(newName)", "Branch renamed to \(newName)"))
    }

    func sharedBranchChanged() async {
        await handleWatcherEvent(.gitMetadata)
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
            errorMessage = error.localizedDescription
        }
    }

    func confirmBranchDeletion(
        _ plan: BranchDeletionPlan, scope: BranchDeletionPlan.Scope, force: Bool = false
    ) async {
        guard pendingBranchDeletion?.id == plan.id, !isBusy, repository.path == plan.path,
              !force || plan.allowsForceDeletion(in: scope),
              let name = plan.names.first, scope == .local || plan.remoteName != nil else { return }
        pendingBranchDeletion = nil
        let label: String
        if plan.isCleanup {
            label = L10n.t("清理 \(plan.names.count) 个已合并的本地分支", "Clean up \(plan.names.count) merged local branches")
        } else if scope == .localAndRemote, let remote = plan.remoteName {
            label = L10n.t("删除本地分支 \(name) 和远程分支 \(remote)", "Delete local branch \(name) and remote branch \(remote)")
        } else if force {
            label = L10n.t("强制删除本地分支 \(name)", "Force delete local branch \(name)")
        } else {
            label = L10n.t("删除本地分支 \(name)", "Delete local branch \(name)")
        }
        await performAction(label) {
            do {
                try await GitService.deleteBranches(plan, scope: scope, force: force)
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

    func deleteTag(_ tag: GitTag) async {
        await performAction(L10n.t("删除标签 \(tag.name)", "Delete tag \(tag.name)")) {
            try await GitService.deleteTag(at: self.repository.path, tag: tag)
            await self.loadBranchesAndMeta(force: true)
            if self.historyLoadedOnce { await self.loadHistory(reset: true) }
        }
    }

    func pushTag(_ tag: GitTag) async {
        await performAction(L10n.t("推送标签 \(tag.name)", "Push tag \(tag.name)")) {
            try await GitService.pushTag(at: self.repository.path, tag: tag)
        }
    }

    // MARK: - Single-Repo Stats

    func loadStats(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let statsRequest { return await statsRequest.value }
        if !force && repoStats != nil && loadedStatsRevision == statsRevision { return }
        let repo = repository
        let request = Task {
            guard !Task.isCancelled else { return }
            let snapshot = await StatsService.loadSingleRepoStats(for: repo)
            guard !Task.isCancelled else { return }
            statsRequest = nil
            if repository.path == repo.path {
                loadedStatsRevision = statsRevision
                repoStats = snapshot
            }
        }
        statsRequest = request
        await request.value
    }
}
