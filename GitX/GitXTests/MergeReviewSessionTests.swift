import Foundation
import Testing
@testable import GitX

@MainActor
struct MergeReviewSessionTests {
    private let first = "Garden/Spring.txt"
    private let second = "Lake/Spring.txt"

    private func file(_ path: String, conflict: String? = "UU") -> GitFileChange {
        GitFileChange(path: path, oldPath: nil, indexKind: nil, workTreeKind: .modified,
                      isStaged: false, isUnstaged: true, isUntracked: false,
                      isConflicted: conflict != nil, conflictCode: conflict)
    }

    private func snapshot(_ path: String, context: String = "Garden", blocks: Int = 1) -> MergeReviewSnapshot {
        let block = "\(context)\n<<<<<<< HEAD\nBlue\n=======\nGold\n>>>>>>> feature/flowers\n"
        let text = String(repeating: block, count: blocks)
        return MergeReviewSnapshot(parsed: ConflictParser.parse(text: text, path: path),
                                   ours: String(repeating: "\(context)\nBlue\n", count: blocks),
                                   theirs: String(repeating: "\(context)\nGold\n", count: blocks),
                                   oursRanges: [:], theirsRanges: [:])
    }

    private func session(selected: String? = nil) -> MergeReviewSession {
        MergeReviewSession(repoPath: "Synthetic", files: [file("Unrelated", conflict: nil), file(first), file(second)],
                           selected: selected)
    }

    private func open(_ session: MergeReviewSession, inline: ParsedConflictFile? = nil,
                      blocks: Int = 1) async throws -> MergeReviewDocument {
        let request = try #require(session.request)
        await session.load(request, inline: inline) { _, path in snapshot(path, blocks: blocks) }
        return try #require(session.current)
    }

    @Test func initialSelectionExcludesCleanFilesAndFollowsCurrentConflict() {
        let review = session(selected: second)
        #expect(review.files.map(\.path) == [first, second])
        #expect(review.selectedPath == second)
        #expect(session(selected: "Unrelated").selectedPath == first)
        review.select("Unrelated")
        #expect(review.selectedPath == second)
    }

    @Test func staleResultsCannotFollowRapidSwitchOrRetry() async throws {
        let review = session()
        let original = try #require(review.request)
        await review.load(original, inline: nil) { _, path in
            review.select(second)
            review.select(first)
            return snapshot(path)
        }
        #expect(review.current == nil)
        #expect(review.request?.id != original.id)
        let replacement = try #require(review.request)
        await review.load(replacement, inline: nil) { _, _ in
            review.reload()
            throw MergeReviewIssue.fileChanged
        }
        #expect(review.loadError == nil)
        let retry = try #require(review.request)
        await review.load(retry, inline: nil) { _, _ in snapshot(second) }
        #expect(review.current == nil && review.loadError != nil)
        review.reload()
        _ = try await open(review)
        #expect(review.loadError == nil)
    }

    @Test func isolatedDraftsAndReloadDiscardOnlyOne() async throws {
        let review = session()
        let a = try await open(review)
        a.draft.edit(NSRange(location: 0, length: 0), replacingWith: "🌱\n")
        review.select(second)
        let b = try await open(review)
        b.draft.choose(.theirs, for: try #require(b.draft.activeBlockID))
        #expect(review.hasDrafts)
        review.select(first)
        #expect(review.current === a)
        #expect(a.draft.text.hasPrefix("🌱"))
        #expect(a.draft.remainingCount == 1)
        review.reload()
        #expect(review.current == nil && review.hasDrafts)
        review.select(second)
        #expect(review.current === b)
        #expect(b.draft.text == "Garden\nGold\n")
        #expect(b.draft.remainingCount == 0)
    }

    @Test func retainedNavigationActionsOnlyMoveTheCurrentFile() async throws {
        let review = session()
        let a = try await open(review, blocks: 3)
        let next = { review.navigate(by: 1) }
        review.select(second)
        next()
        #expect(review.current == nil && a.draft.navigationRevision == 0)

        let b = try await open(review, blocks: 3)
        let previous = { review.navigate(by: -1) }
        next()
        #expect(a.draft.activeBlockID == 1 && b.draft.activeBlockID == 2)
        review.select(first)
        previous()
        #expect(a.draft.activeBlockID == 3 && b.draft.activeBlockID == 2)
        next()
        #expect(a.draft.activeBlockID == 1 && b.draft.activeBlockID == 2)
        #expect(a.draft.navigationRevision == 2 && b.draft.navigationRevision == 1)
        #expect(!review.hasDrafts)
    }

    @Test func inlineCustomResolutionSurvivesOpeningAndClosingWithoutSaving() async throws {
        var inline = snapshot(first).parsed
        guard case var .conflict(block) = inline.segments[1] else { Issue.record("Missing conflict"); return }
        block.choice = .custom("Violet 🌷")
        inline.segments[1] = .conflict(block)
        let review = session()
        let document = try await open(review, inline: inline)
        #expect(document.draft.text == "Garden\nViolet 🌷\n")
        #expect(review.hasDrafts && document.draft.remainingCount == 0)
        document.draft.edit(NSRange(location: 0, length: 0), replacingWith: "Only here\n")
        #expect(ConflictParser.render(file: inline) == "Garden\nViolet 🌷\n")
        review.select(second)
        #expect(review.inlineTarget(keeping: inline) == first)
        #expect(review.inlineTarget(keeping: snapshot(first).parsed) == second)
        let reopened = try await open(session(), inline: inline)
        #expect(reopened.draft.text == "Garden\nViolet 🌷\n")
        let stale = session()
        let request = try #require(stale.request)
        await stale.load(request, inline: inline) { _, path in snapshot(path, context: "Changed") }
        #expect(stale.current == nil && stale.loadError != nil)
        #expect(inline.hasAnySelection)
    }

    @Test func saveGuardsUnresolvedOtherFilesAndReentryThenAdvances() async throws {
        let review = session()
        let a = try await open(review)
        var saves = 0
        await review.save(a) { _, _ in saves += 1; return [] }
        #expect(saves == 0)
        a.draft.choose(.ours, for: try #require(a.draft.activeBlockID))
        review.select(second)
        let b = try await open(review)
        b.draft.edit(NSRange(location: 0, length: 0), replacingWith: "Keep\n")
        await review.save(a) { _, _ in saves += 1; return [] }
        #expect(saves == 0)
        review.select(first)
        await review.save(a) { snapshot, text in
            #expect(review.isSaving)
            let navigation = a.draft.navigationRevision
            review.navigate(by: 1)
            #expect(a.draft.navigationRevision == navigation)
            saves += 1
            review.select(second)
            review.sync([])
            review.reload()
            #expect(review.current === a)
            await review.save(a) { _, _ in saves += 1; return [] }
            #expect(snapshot.parsed.path == first && text == "Garden\nBlue\n")
            return [file(second)]
        }
        #expect(saves == 1 && !review.isSaving)
        #expect(review.current === b && review.documents[first] == nil)
        #expect(b.draft.text.hasPrefix("Keep") && review.hasDrafts)
        b.draft.choose(.manual, for: try #require(b.draft.activeBlockID))
        await review.save(b) { _, _ in [] }
        #expect(review.files.isEmpty && review.current == nil && !review.hasDrafts)
    }

    @Test func failedSaveAndExternalResolutionPreserveDraftForCopying() async throws {
        let review = session()
        let a = try await open(review)
        a.draft.choose(.theirs, for: try #require(a.draft.activeBlockID))
        await review.save(a) { _, _ in throw MergeReviewIssue.fileChanged }
        #expect(review.current === a && !review.isSaving && a.saveError != nil)
        review.sync([file(second)])
        #expect(review.current === a && review.hasDrafts)
        #expect(review.detachedPaths == [first])
        await review.save(a) { _, _ in
            Issue.record("An externally resolved draft must be read-only for staging")
            return []
        }
        review.reload()
        #expect(review.current === a)
        #expect(a.draft.text == "Garden\nGold\n")
    }

    @Test func deleteModifyUsesInlineFallbackWithoutLoadingSides() async throws {
        let review = MergeReviewSession(repoPath: "Synthetic", files: [file(first, conflict: "DU")], selected: nil)
        let request = try #require(review.request)
        await review.load(request, inline: nil) { _, path in
            Issue.record("Unexpected read of missing side")
            return snapshot(path)
        }
        #expect(review.current == nil && review.loadError != nil && !review.hasDrafts)
    }

    @Test func switchingWorktreesInvalidatesRequestsAndPreservesOnlyUnsavedText() async throws {
        let scope = MergeReviewState.Scope(repositoryID: UUID(), repoPath: "DemoA", head: "green",
                                           operation: .merge, mergeHead: nil)
        let other = MergeReviewState.Scope(repositoryID: scope.repositoryID, repoPath: "DemoB", head: "green",
                                           operation: .merge, mergeHead: nil)
        let current = MergeReviewState(scope: scope, conflicts: [file(first)], resolvedPaths: [second])
        let next = MergeReviewState(scope: other, conflicts: [file(first)], resolvedPaths: [second])
        let review = MergeReviewSession(repoPath: scope.repoPath, files: current.files, selected: first, scope: scope)
        let unfinished = try await open(review)
        unfinished.draft.choose(.theirs, for: try #require(unfinished.draft.activeBlockID))
        review.select(second)
        let target = try #require(review.request)
        #expect(!target.file.isConflicted && review.canWrite(in: current))
        await review.load(target, inline: nil) { _, path in
            review.sync(with: next)
            return snapshot(path)
        }
        #expect(review.invalidated && !review.matches(next) && !review.canWrite(in: next))
        #expect(review.current === unfinished && review.loadError == nil)
        #expect(review.detachedPaths == [first] && review.unresolvedCount == 0)
        #expect(review.documents[second] == nil && review.hasDrafts)
        review.sync(with: current)
        #expect(!review.matches(current) && !review.canWrite(in: current) && review.current === unfinished)
    }

    @Test func externalResolutionCannotRebindAnOpenConflictOrItsInlineDraft() async throws {
        let scope = MergeReviewState.Scope(repositoryID: UUID(), repoPath: "Demo", head: "green",
                                           operation: .merge, mergeHead: nil)
        let state = MergeReviewState(scope: scope, conflicts: [], resolvedPaths: [first, second])
        let review = MergeReviewSession(repoPath: scope.repoPath, files: [file(first), file(second)],
                                        selected: first, scope: scope)
        let dirty = try await open(review)
        dirty.draft.choose(.ours, for: try #require(dirty.draft.activeBlockID))
        review.select(second)
        _ = try await open(review)
        let previous = review.request?.id
        review.sync(with: state)
        #expect(review.request?.id != previous && review.current == nil)
        #expect(review.unresolvedCount == 0 && review.files.count == 2)
        let next = try #require(review.request)
        await review.load(next, inline: nil) { _, path in snapshot(path) }
        #expect(review.loadError != nil && review.current == nil)
        review.reopen(second)
        #expect(review.request?.id != next.id && review.selectedPath == second && review.loadError == nil)
        review.select(first)
        #expect(review.current === dirty && review.detachedPaths == [first] && !review.canWrite(in: state))
        #expect(review.files.filter { $0.path == first }.count == 1)
        #expect(review.canReload(in: state))
        review.reload(from: state)
        #expect(review.current == nil && review.request?.file.isConflicted == false)
        #expect(!review.hasDrafts && review.detachedPaths.isEmpty && review.selectedPath == first)
    }

    @Test func bothInlineEditorsProtectUnappliedInput() {
        var tabs = InlineConflictEdits.defaultValue
        InlineConflictEdits.reduce(value: &tabs) { [.changes] }
        InlineConflictEdits.reduce(value: &tabs) { [] }
        InlineConflictEdits.reduce(value: &tabs) { [.history] }
        #expect(tabs == [.changes, .history])
    }

    @Test func sheetFitsVisibleFrameAndPreservesTitleBarSpace() {
        #expect(MergeReviewLayout.sheetSize(for: nil) == CGSize(width: 1380, height: 820))
        for visible in [CGSize(width: 860, height: 600), CGSize(width: 1280, height: 832), CGSize(width: 2560, height: 1380)] {
            let fitted = MergeReviewLayout.sheetSize(for: visible)
            #expect(fitted.width <= visible.width * 0.92 && fitted.width <= 1380)
            #expect(fitted.height <= visible.height - 80 && fitted.height <= 820)
        }
    }
}
