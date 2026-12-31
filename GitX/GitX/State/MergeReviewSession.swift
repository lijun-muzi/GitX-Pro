import Foundation
import Observation

/// The staged index can match HEAD exactly. Keep these paths out of the
/// workspace diff and out of the count that gates Continue Merge.
struct MergeReviewState: Equatable {
    struct Scope: Equatable {
        let repositoryID: UUID
        let repoPath: String
        let head: String?
        let operation: GitOperationKind?
        let mergeHead: MergeReviewFile?
    }

    let scope: Scope
    let conflicts: [GitFileChange]
    let resolvedPaths: Set<String>
    var refreshFailed = false

    func canReopen(_ path: String) -> Bool {
        guard let index = resolvedPaths.firstIndex(of: path) else { return false }
        return resolvedPaths[index].utf8.elementsEqual(path.utf8)
    }

    var files: [GitFileChange] {
        let unresolved = Set(conflicts.map(\.path))
        return conflicts + resolvedPaths.subtracting(unresolved).sorted().map {
            GitFileChange(path: $0, oldPath: nil, indexKind: nil, workTreeKind: nil,
                          isStaged: true, isUnstaged: false, isUntracked: false, isConflicted: false)
        }
    }
}

/// Each editor keeps its own binding. A late callback from an outgoing
/// NSTextView must never edit the next file, even on an A → B → A switch.
@MainActor @Observable
final class MergeReviewDocument {
    let snapshot: MergeReviewSnapshot
    var draft: MergeDraft
    var saveError: String?
    @ObservationIgnored private var comparison: (revision: Int, changed: Bool)?

    var isReopening: Bool { snapshot.stagedResult != nil }
    var hasChanges: Bool {
        guard let result = snapshot.stagedResult, draft.isDirty else { return draft.isDirty }
        if let comparison, comparison.revision == draft.revision { return comparison.changed }
        let changed = draft.text.utf8.count != result.utf8.count || !draft.text.utf8.elementsEqual(result.utf8)
        comparison = (draft.revision, changed)
        return changed
    }
    var readyToSave: Bool { draft.remainingCount == 0 && (!isReopening || hasChanges) }

    init(snapshot: MergeReviewSnapshot, inline: ParsedConflictFile?) async throws {
        self.snapshot = snapshot
        if let result = snapshot.stagedResult {
            draft = try await Self.restore(snapshot, result: result)
        } else {
            draft = MergeDraft(snapshot: snapshot)
            if let inline, inline.path == snapshot.parsed.path, inline.hasAnySelection,
               !draft.importChoices(from: inline) {
                throw MergeReviewIssue.inlineChanged
            }
        }
    }

    nonisolated private static func restore(_ snapshot: MergeReviewSnapshot, result: String) async throws -> MergeDraft {
        try Task.checkCancellation()
        return try MergeDraft(reopening: snapshot, result: result)
    }
}

enum MergeReviewIssue: LocalizedError {
    case inlineChanged, fileChanged, unsupported

    var errorDescription: String? {
        switch self {
        case .inlineChanged:
            L10n.t("文件已变化，无法安全带入原有选择。请返回就地编辑器检查，原选择仍保留。",
                   "The file changed. Your choices are still in the inline editor. Review them there before continuing.")
        case .fileChanged:
            L10n.t("冲突状态已变化。请核对工作区后再处理此文件。",
                   "The conflict changed. Check the working tree before resolving this file.")
        case .unsupported:
            L10n.t("此文件没有可合并的文本冲突块。请在就地编辑器中处理。",
                   "This file has no text conflicts to merge. Use the inline editor.")
        }
    }
}

@MainActor @Observable
final class MergeReviewSession: Identifiable {
    struct Request: Equatable {
        let id = UUID()
        let file: GitFileChange
    }

    let id = UUID()
    let repoPath: String
    private let scope: MergeReviewState.Scope?
    private(set) var files: [GitFileChange]
    private(set) var request: Request?
    private(set) var documents: [String: MergeReviewDocument] = [:]
    private(set) var detachedPaths: Set<String> = []
    private(set) var loadError: String?
    private(set) var isSaving = false
    private(set) var invalidated = false

    var selectedPath: String? { request?.file.path }
    var current: MergeReviewDocument? { selectedPath.flatMap { documents[$0] } }
    var hasDrafts: Bool { documents.values.contains { $0.hasChanges } }
    private(set) var unresolvedCount: Int

    func matches(_ state: MergeReviewState) -> Bool {
        !invalidated && scope == state.scope && repoPath.utf8.elementsEqual(state.scope.repoPath.utf8)
    }

    func canWrite(in state: MergeReviewState) -> Bool {
        guard matches(state), let file = request?.file, !detachedPaths.contains(file.path) else { return false }
        return file.isConflicted
            ? state.conflicts.contains { $0.path.utf8.elementsEqual(file.path.utf8) }
            : state.canReopen(file.path)
    }

    func inlineTarget(keeping inline: ParsedConflictFile?) -> String? {
        if let inline, inline.hasAnySelection { return inline.path }
        return selectedPath
    }

    convenience init(model: RepositoryWorkspaceModel, reopening path: String? = nil) {
        let state = model.mergeReviewState
        self.init(repoPath: model.repository.path, files: state.files,
                  selected: path ?? model.selectedFile?.path, scope: state.scope)
    }

    init(repoPath: String, files: [GitFileChange], selected: String?, scope: MergeReviewState.Scope? = nil) {
        self.repoPath = repoPath
        self.scope = scope
        self.files = scope == nil ? files.filter(\.isConflicted) : files
        self.unresolvedCount = files.count(where: \.isConflicted)
        request = (self.files.first { file in selected.map { file.path.utf8.elementsEqual($0.utf8) } == true }
                   ?? self.files.first).map { Request(file: $0) }
    }

    func select(_ path: String) {
        guard !isSaving, path != selectedPath, let file = files.first(where: { $0.path.utf8.elementsEqual(path.utf8) }) else { return }
        // A previously viewed stage-0 result may have been edited outside the app.
        if !file.isConflicted, documents[path]?.hasChanges == false { documents[path] = nil }
        loadError = nil
        request = Request(file: file)
    }

    func reopen(_ path: String) {
        guard !isSaving, !invalidated, !detachedPaths.contains(path),
              files.contains(where: { !$0.isConflicted && $0.path.utf8.elementsEqual(path.utf8) }) else { return }
        if path != selectedPath {
            select(path)
        } else if loadError != nil {
            reload()
        } else {
            // Locate the same block again without replacing text or clearing undo.
            navigate(by: 0)
        }
    }

    // SwiftUI can retain a shortcut action across file switches.
    func navigate(by step: Int) {
        guard !isSaving, let current else { return }
        current.draft.navigate(by: step)
    }

    func canReload(in state: MergeReviewState) -> Bool {
        guard matches(state), let path = selectedPath else { return false }
        return state.canReopen(path) || state.conflicts.contains { $0.path.utf8.elementsEqual(path.utf8) }
    }

    func reload(from state: MergeReviewState? = nil) {
        guard !isSaving, let path = selectedPath else { return }
        if let state {
            guard canReload(in: state), let file = state.files.first(where: { $0.path.utf8.elementsEqual(path.utf8) }) else { return }
            documents[path] = nil
            sync(with: state)
            request = Request(file: file)
            loadError = nil
            return
        }
        guard let file = files.first(where: { $0.path == path }), !detachedPaths.contains(path) else { return }
        documents[file.path] = nil
        loadError = nil
        request = Request(file: file)
    }

    func load(_ target: Request, inline: ParsedConflictFile?) async {
        await load(target, inline: inline, using: target.file.isConflicted
                   ? MergeReviewSnapshot.load : MergeReviewSnapshot.loadResolved)
    }

    func load(_ target: Request, inline: ParsedConflictFile?,
              using read: (String, String) async throws -> MergeReviewSnapshot) async {
        guard target == request, current == nil, !isSaving else { return }
        let path = target.file.path
        do {
            guard target.file.conflictKind?.isDeleteModify != true else { throw MergeReviewIssue.unsupported }
            let snapshot = try await read(repoPath, path)
            guard !Task.isCancelled, target == request, current == nil else { return }
            let parsed = snapshot.parsed
            guard parsed.path.utf8.elementsEqual(path.utf8),
                  (snapshot.stagedResult == nil) == target.file.isConflicted else { throw MergeReviewIssue.fileChanged }
            guard parsed.existsOnDisk, !parsed.isBinary, parsed.totalConflictCount > 0 else {
                throw MergeReviewIssue.unsupported
            }
            let document = try await MergeReviewDocument(snapshot: snapshot, inline: inline)
            guard !Task.isCancelled, target == request, current == nil else { return }
            documents[path] = document
            loadError = nil
        } catch {
            guard !Task.isCancelled, target == request, current == nil else { return }
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func save(_ document: MergeReviewDocument, in model: RepositoryWorkspaceModel) async -> Bool {
        let before = model.mergeReviewState
        guard canWrite(in: before) else { return false }
        let saved = await save(document) { snapshot, text in
            _ = try await model.saveMergeReview(snapshot, result: text, repoPath: repoPath)
            let state = model.mergeReviewState
            return matches(state) ? state.files : []
        }
        // Observation can deliver a watcher update during the write, while sync
        // is intentionally paused. Reconcile it even when the write failed.
        let latest = model.mergeReviewState
        if !matches(latest) || (!saved && latest != before) { sync(with: latest) }
        return saved
    }

    @discardableResult
    func save(_ document: MergeReviewDocument,
              using write: (MergeReviewSnapshot, String) async throws -> [GitFileChange]) async -> Bool {
        guard !isSaving, current === document, document.readyToSave,
              let path = selectedPath, !detachedPaths.contains(path),
              let index = files.firstIndex(where: { $0.path == path }) else { return false }
        isSaving = true
        defer { isSaving = false }
        document.saveError = nil
        do {
            let remaining = try await write(document.snapshot, document.draft.text)
            documents[path] = nil
            updateFiles(remaining, savedIndex: index)
            return true
        } catch {
            document.saveError = error.localizedDescription
            return false
        }
    }

    func sync(_ conflicts: [GitFileChange]) {
        guard !isSaving else { return }
        updateFiles(conflicts, savedIndex: nil)
    }

    func sync(with state: MergeReviewState) {
        guard !isSaving else { return }
        if !matches(state) { invalidated = true }
        sync(invalidated ? [] : state.files)
    }

    private func updateFiles(_ live: [GitFileChange], savedIndex: Int?) {
        let selected = request?.file
        unresolvedCount = live.count(where: \.isConflicted)
        let active = Dictionary(live.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        // A path can change from unmerged to stage 0 (or back) in another process.
        // Never rebind an unsaved draft to that new file, even if it changes back.
        let detached = files.filter { file in
            guard documents[file.path]?.hasChanges == true else { return false }
            guard let row = active[file.path], row.path.utf8.elementsEqual(file.path.utf8) else { return true }
            return detachedPaths.contains(file.path) || file.isConflicted != row.isConflicted
        }
        detachedPaths = Set(detached.map(\.path))
        files = live.filter { !detachedPaths.contains($0.path) } + detached
        documents = documents.filter { path, document in
            if detachedPaths.contains(path) { return true }
            guard let file = active[path], file.path.utf8.elementsEqual(path.utf8) else { return false }
            return document.isReopening != file.isConflicted
        }
        let same = files.first { row in selected.map { row.path.utf8.elementsEqual($0.path.utf8) } == true }
        if savedIndex == nil, let same, same.isConflicted == selected?.isConflicted { return }
        loadError = nil
        let pending = live.filter { $0.isConflicted && !detachedPaths.contains($0.path) }
        if let savedIndex, selected?.isConflicted == true, !pending.isEmpty {
            request = Request(file: pending[min(savedIndex, pending.count - 1)])
        } else {
            request = (same ?? files.first).map { Request(file: $0) }
        }
    }
}
