import Foundation
import Observation

/// Each editor keeps its own binding. A late callback from an outgoing
/// NSTextView must never edit the next file, even on an A → B → A switch.
@MainActor @Observable
final class MergeReviewDocument {
    let snapshot: MergeReviewSnapshot
    var draft: MergeDraft
    var saveError: String?

    init(snapshot: MergeReviewSnapshot, inline: ParsedConflictFile?) throws {
        var draft = MergeDraft(snapshot: snapshot)
        if let inline, inline.path == snapshot.parsed.path, inline.hasAnySelection,
           !draft.importChoices(from: inline) {
            throw MergeReviewIssue.inlineChanged
        }
        self.snapshot = snapshot
        self.draft = draft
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
    private(set) var files: [GitFileChange]
    private(set) var request: Request?
    private(set) var documents: [String: MergeReviewDocument] = [:]
    private(set) var detachedPaths: Set<String> = []
    private(set) var loadError: String?
    private(set) var isSaving = false

    var selectedPath: String? { request?.file.path }
    var current: MergeReviewDocument? { selectedPath.flatMap { documents[$0] } }
    var hasDrafts: Bool { documents.values.contains { $0.draft.isDirty } }

    func inlineTarget(keeping inline: ParsedConflictFile?) -> String? {
        if let inline, inline.hasAnySelection { return inline.path }
        return selectedPath
    }

    convenience init(model: RepositoryWorkspaceModel) {
        self.init(repoPath: model.repository.path, files: model.conflictedFiles, selected: model.selectedFile?.path)
    }

    init(repoPath: String, files: [GitFileChange], selected: String?) {
        self.repoPath = repoPath
        self.files = files.filter(\.isConflicted)
        request = (self.files.first { $0.path == selected } ?? self.files.first).map { Request(file: $0) }
    }

    func select(_ path: String) {
        guard !isSaving, path != selectedPath, let file = files.first(where: { $0.path == path }) else { return }
        loadError = nil
        request = Request(file: file)
    }

    // SwiftUI can retain a shortcut action across file switches.
    func navigate(by step: Int) {
        guard !isSaving, let current else { return }
        current.draft.navigate(by: step)
    }

    func reload() {
        guard !isSaving, let file = files.first(where: { $0.path == selectedPath }),
              !detachedPaths.contains(file.path) else { return }
        documents[file.path] = nil
        loadError = nil
        request = Request(file: file)
    }

    func load(_ target: Request, inline: ParsedConflictFile?,
              using read: (String, String) async throws -> MergeReviewSnapshot = MergeReviewSnapshot.load) async {
        guard target == request, current == nil, !isSaving else { return }
        let path = target.file.path
        do {
            guard target.file.conflictKind?.isDeleteModify != true else { throw MergeReviewIssue.unsupported }
            let snapshot = try await read(repoPath, path)
            guard !Task.isCancelled, target == request, current == nil else { return }
            let parsed = snapshot.parsed
            guard parsed.path.utf8.elementsEqual(path.utf8) else { throw MergeReviewIssue.fileChanged }
            guard parsed.existsOnDisk, !parsed.isBinary, parsed.totalConflictCount > 0 else {
                throw MergeReviewIssue.unsupported
            }
            documents[path] = try MergeReviewDocument(snapshot: snapshot, inline: inline)
            loadError = nil
        } catch {
            guard !Task.isCancelled, target == request, current == nil else { return }
            loadError = error.localizedDescription
        }
    }

    func save(_ document: MergeReviewDocument,
              using write: (MergeReviewSnapshot, String) async throws -> [GitFileChange]) async {
        guard !isSaving, current === document, document.draft.remainingCount == 0,
              let path = selectedPath, !detachedPaths.contains(path),
              let index = files.firstIndex(where: { $0.path == path }) else { return }
        isSaving = true
        defer { isSaving = false }
        document.saveError = nil
        do {
            let remaining = try await write(document.snapshot, document.draft.text)
            documents[path] = nil
            updateFiles(remaining, nextIndex: index)
        } catch {
            document.saveError = error.localizedDescription
        }
    }

    func sync(_ conflicts: [GitFileChange]) {
        guard !isSaving else { return }
        updateFiles(conflicts, nextIndex: nil)
    }

    private func updateFiles(_ conflicts: [GitFileChange], nextIndex: Int?) {
        let live = Set(conflicts.map(\.path))
        // An external resolution may remove a file while its draft is open.
        // Keep the text accessible for copying, but the model forbids staging it.
        let detached = files.filter { !live.contains($0.path) && documents[$0.path]?.draft.isDirty == true }
        detachedPaths = Set(detached.map(\.path))
        files = conflicts + detached
        documents = documents.filter { live.contains($0.key) || $0.value.draft.isDirty }
        if nextIndex == nil, files.contains(where: { $0.path == selectedPath }) { return }
        loadError = nil
        request = files.isEmpty ? nil : Request(file: files[min(nextIndex ?? 0, files.count - 1)])
    }
}
