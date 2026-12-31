import Foundation
import Testing
@testable import GitX

@MainActor
struct MergeReviewWorkspaceTests {
    @Test(arguments: ["file", "staged", "index", "operation"], [false, true])
    func staleInlineDraftCannotOverwriteExternalWork(change: String, openDetails: Bool) async throws {
        try await withConflict { demo, model in
            let before = try #require(model.activeConflictFile)
            let session = MergeReviewSession(model: model)
            if openDetails {
                let request = try #require(session.request)
                await session.load(request, inline: before)
                try #require(session.current?.draft.remainingCount == 0)
            }
            switch change {
            case "file":
                try Data("External edit\n".utf8).write(to: demo.file)
            case "staged":
                try Data("External resolution\n".utf8).write(to: demo.file)
                try await demo.git("add", "--", demo.path)
            case "index":
                let oid = try await demo.git("rev-parse", ":1:\(demo.path)").trimmingCharacters(in: .newlines)
                let step = Data("100644 \(oid) 2\t\(demo.path)\0".utf8)
                _ = try await demo.runner.run(args: ["update-index", "-z", "--index-info"], in: demo.root.path, stdinData: step)
            default:
                try await demo.git("merge", "--quit")
            }
            let index = demo.root.appendingPathComponent(".git/index")
            let disk = try Data(contentsOf: demo.file)
            let expected = try Data(contentsOf: index)
            if openDetails {
                let doc = try #require(session.current)
                await session.save(doc) { snapshot, text in
                    try await model.saveMergeReview(snapshot, result: text, repoPath: session.repoPath)
                }
                #expect(doc.saveError != nil && session.hasDrafts)
                #expect(model.inlineConflictChanged)
            }
            await model.saveAndStageResolvedConflict()
            #expect(model.inlineConflictChanged && model.errorMessage != nil && !model.isBusy)
            #expect(model.activeConflictFile == before)
            #expect(try Data(contentsOf: demo.file) == disk)
            #expect(try Data(contentsOf: index) == expected)
            await model.refreshStatusAndChanges()
            #expect(model.activeConflictFile == before && model.inlineConflictChanged)
        }
    }

    @Test func unchangedInlineDraftSavesOnlyItsLiteralPath() async throws {
        try await withConflict { demo, model in
            let unrelated = demo.root.appendingPathComponent("look 1 🌱.txt")
            try Data("new text".utf8).write(to: unrelated)
            try await demo.git("add", "--", unrelated.lastPathComponent)
            await model.saveAndStageResolvedConflict()
            #expect(model.errorMessage == nil && !model.hasConflicts)
            #expect(try await demo.git("show", ":\(demo.path)") == "orchard\nviolet\n")
            #expect(try await demo.git("show", ":\(unrelated.lastPathComponent)") == "new text")
            #expect(model.operationInProgress?.kind == .merge)
        }
    }

    @Test func invalidUTF8RequiresExternalResolutionAndStagesOnlyTheOriginalBytes() async throws {
        try await withConflict { demo, model in
            let change = try #require(model.selectedFile)
            let prefix = Data([0x63, 0x61, 0x66, 0xe9, 0x0a])
            let invalid = prefix + Data("<<<<<<< HEAD\ngreen\n=======\ngold\n>>>>>>> autumn\n".utf8)
            try await reload(invalid, in: demo, model: model)
            let file = try #require(model.activeConflictFile)
            #expect(model.inlineEncodingUnsupported && !file.isBinary && file.segments.isEmpty)
            let before = try await demo.git("ls-files", "-u")
            model.resolveAllConflictBlocks(with: .ours)
            await model.saveAndStageResolvedConflict()
            #expect(model.errorMessage?.contains("UTF-8") == true && !model.inlineConflictChanged)
            await model.markConflictedFileResolved(change)
            try await waitForInlineLoad(model)
            #expect(try Data(contentsOf: demo.file) == invalid)
            #expect(try await demo.git("ls-files", "-u") == before)

            let external = prefix + Data("violet\n".utf8)
            try external.write(to: demo.file)
            let expected = try await demo.git("hash-object", "--", demo.path)
            await model.markConflictedFileResolved(change)
            #expect(!model.hasConflicts && !model.inlineEncodingUnsupported && model.errorMessage == nil)
            #expect(try Data(contentsOf: demo.file) == external)
            #expect(try await demo.git("rev-parse", ":\(demo.path)") == expected)
        }
    }

    @Test func binaryAndRecheckedUTF8KeepTheirOriginalEditors() async throws {
        try await withConflict { demo, model in
            try await reload(Data([0xff, 0xff, 0x00]), in: demo, model: model)
            #expect(model.activeConflictFile?.isBinary == true && !model.inlineEncodingUnsupported)
            try await reload(Data([0xff, 0xff]), in: demo, model: model)
            #expect(model.inlineEncodingUnsupported)
            let original = "🍑\r\n<<<<<<< HEAD\r\ngreen\r\n=======\r\ngold\r\n>>>>>>> autumn\r\nend"
            try await reload(Data(original.utf8), in: demo, model: model)
            #expect(!model.inlineEncodingUnsupported && model.activeConflictFile?.totalConflictCount == 1)
            model.resolveAllConflictBlocks(with: .custom("紫色"))
            await model.saveAndStageResolvedConflict()
            #expect(!model.hasConflicts && model.errorMessage == nil)
            #expect(try Data(contentsOf: demo.file) == Data("🍑\r\n紫色\r\nend".utf8))
        }
    }

    @Test func largeUTF8StaysEditableInlineWithoutExpandingTheThreePaneLimit() async throws {
        try await withConflict { demo, model in
            let line = String(repeating: "a", count: 1023) + "\n"
            let context = String(repeating: line, count: 2049)
            let original = context + "<<<<<<< HEAD\ngreen\n=======\ngold\n>>>>>>> autumn\n"
            try await reload(Data(original.utf8), in: demo, model: model)
            try #require(model.activeConflictFile?.totalConflictCount == 1)
            await #expect(throws: MergeReviewError.tooLarge) {
                try await MergeReviewSnapshot.load(repoPath: demo.root.path, filePath: demo.path, runner: demo.runner)
            }
            model.resolveAllConflictBlocks(with: .custom("violet"))
            await model.saveAndStageResolvedConflict()
            #expect(model.errorMessage == nil && !model.hasConflicts && !model.inlineConflictChanged)
            let saved = try Data(contentsOf: demo.file)
            #expect(saved.count > MergeReviewSource.byteLimit)
            #expect(saved.elementsEqual((context + "violet\n").utf8))
            let expected = try await demo.git("hash-object", "--", demo.path)
            #expect(try await demo.git("rev-parse", ":\(demo.path)") == expected)
        }
    }

    @Test func abortReportsGitFailureWithoutLosingExistingChoices() async throws {
        try await withConflict { demo, model in
            let before = try #require(model.activeConflictFile)
            let lock = demo.root.appendingPathComponent(".git/index.lock")
            try Data("busy".utf8).write(to: lock, options: .withoutOverwriting)
            await model.abortCurrentOperation()
            #expect(model.errorMessage?.contains("index.lock") == true)
            #expect(model.operationInProgress?.kind == .merge && model.hasConflicts)
            #expect(model.selectedTab == .history && model.activeConflictFile == before)
            #expect(try Data(contentsOf: lock) == Data("busy".utf8))
            try FileManager.default.removeItem(at: lock)
            await model.abortCurrentOperation()
            #expect(model.errorMessage == nil && !model.hasConflicts && model.operationInProgress == nil)
        }
    }

    private func load(_ session: MergeReviewSession, inline: ParsedConflictFile? = nil) async throws -> MergeReviewDocument {
        let request = try #require(session.request)
        await session.load(request, inline: inline)
        try #require(session.loadError == nil, "\(session.loadError ?? "")")
        return try #require(session.current)
    }

    @Test func reopenTargetsOnlyTheSelectedPathAndKeepsOtherDrafts() async throws {
        let second = "冬天/look [1] 🌱.txt"
        let third = "果园/树.txt"
        try await withConflict(also: [second, third]) { demo, model in
            let inline = try #require(model.activeConflictFile)
            let review = MergeReviewSession(model: model)
            let first = try await load(review, inline: inline)
            var stale = inline
            guard case var .conflict(block) = stale.segments[1] else { Issue.record("Missing conflict"); return }
            block.choice = .custom("stale inline choice")
            stale.segments[1] = .conflict(block)
            try #require(await review.save(first, in: model))
            #expect(review.unresolvedCount == 2 && review.files.count == 3)
            #expect(model.hasConflicts && model.mergeReviewState.canReopen(demo.path))
            review.select(second)
            let other = try await load(review)
            other.draft.choose(.theirs, for: try #require(other.draft.activeBlockID))
            try #require(await review.save(other, in: model))
            #expect(review.selectedPath == third && review.unresolvedCount == 1)
            #expect(model.conflictedFiles.map(\.path) == [third])

            let ordinary = demo.root.appendingPathComponent("ordinary.txt")
            try Data("staged only\n".utf8).write(to: ordinary)
            try await demo.git("add", "--", ordinary.lastPathComponent)
            try Data("extra work\n".utf8).write(to: ordinary)
            model.fileFilterText = "unrelated filter"
            await model.refreshStatusAndChanges()
            #expect(!model.mergeReviewState.canReopen(ordinary.lastPathComponent))
            let reopened = MergeReviewSession(model: model, reopening: demo.path)
            #expect(reopened.files.count == 3 && reopened.selectedPath == demo.path)
            let index = demo.root.appendingPathComponent(".git/index")
            let before = try Data(contentsOf: index)
            let disk = try Data(contentsOf: demo.file)
            let remaining = try await demo.git("ls-files", "-u")
            let chosen = try await load(reopened, inline: stale)
            #expect(chosen.isReopening && !chosen.readyToSave && !reopened.hasDrafts)
            #expect(chosen.draft.text == "orchard\nviolet\n")
            #expect(await reopened.save(chosen, in: model) == false)
            chosen.draft.edit(NSRange(location: 0, length: 1), replacingWith: "O")
            #expect(chosen.readyToSave)
            chosen.draft.edit(NSRange(location: 0, length: 1), replacingWith: "o")
            #expect(!chosen.readyToSave && !reopened.hasDrafts)
            reopened.select(second)
            let otherStaged = try await load(reopened)
            #expect(otherStaged.draft.text == "orchard\ngold\n")
            otherStaged.draft.edit(NSRange(location: 0, length: 0), replacingWith: "draft\n")
            let position = otherStaged.draft.navigationRevision
            reopened.reopen(second)
            #expect(reopened.current === otherStaged && otherStaged.draft.navigationRevision == position + 1)
            #expect(otherStaged.draft.text == "draft\norchard\ngold\n" && otherStaged.hasChanges)
            reopened.select(third)
            let unfinished = try await load(reopened)
            unfinished.draft.choose(.both, for: try #require(unfinished.draft.activeBlockID))
            reopened.reopen(demo.path)
            let current = try await load(reopened)
            #expect(try Data(contentsOf: index) == before)
            #expect(try Data(contentsOf: demo.file) == disk)
            current.draft.edit(NSRange(location: 0, length: 0), replacingWith: "蓝色\n")
            try #require(await reopened.save(current, in: model))
            #expect(model.fileFilterText == "unrelated filter")
            #expect(try await demo.git("show", ":\(demo.path)") == "蓝色\norchard\nviolet\n")
            #expect(try await demo.git("show", ":\(second)") == "orchard\ngold\n")
            #expect(try await demo.git("show", ":\(ordinary.lastPathComponent)") == "staged only\n")
            #expect(try Data(contentsOf: ordinary) == Data("extra work\n".utf8))
            #expect(try await demo.git("ls-files", "-u") == remaining)
            #expect(reopened.documents[third] === unfinished && reopened.documents[second] === otherStaged)
            #expect(reopened.hasDrafts && reopened.unresolvedCount == 1 && reopened.files.count == 3)
            let again = try await load(reopened)
            #expect(again.draft.text == "蓝色\norchard\nviolet\n" && !again.readyToSave)
        }
    }

    @Test(arguments: [false, true])
    func noDiffResolutionSurvivesWorkspaceRecreationUntilAbortOrCommit(commit: Bool) async throws {
        try await withConflict { demo, model in
            model.resolveAllConflictBlocks(with: .ours)
            let review = MergeReviewSession(model: model)
            let first = try await load(review, inline: model.activeConflictFile)
            try #require(await review.save(first, in: model))
            #expect(!model.hasConflicts && model.changes.isEmpty && model.hasReviewableConflicts)
            #expect(review.unresolvedCount == 0 && review.files.map(\.path) == [demo.path])
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: demo.root.deletingLastPathComponent().appendingPathComponent("Reopened")))
            store.settings.autoRefreshEnabled = false
            let fresh = RepositoryWorkspaceModel(repository: model.repository, appStore: store)
            defer { fresh.stopWatching(); withExtendedLifetime(store) {} }
            await fresh.refreshStatusAndChanges()
            try #require(fresh.mergeReviewState.canReopen(demo.path))
            let reopened = MergeReviewSession(model: fresh)
            let document = try await load(reopened)
            #expect(document.draft.text == "orchard\ngreen\n")
            document.draft.choose(.theirs, for: try #require(document.draft.activeBlockID), replacingEdits: true)
            try #require(await reopened.save(document, in: fresh))
            #expect(fresh.operationInProgress?.kind == .merge && !fresh.hasConflicts)
            let next = try await load(reopened)
            #expect(next.draft.text == "orchard\ngold\n")
            next.draft.edit(NSRange(location: 0, length: 0), replacingWith: "draft\n")
            if commit {
                try await demo.git("commit", "-m", "finish orchard")
            } else {
                try await demo.git("merge", "--abort")
            }
            await fresh.refreshStatusAndChanges()
            reopened.sync(with: fresh.mergeReviewState)
            #expect(fresh.operationInProgress == nil && !fresh.hasReviewableConflicts)
            #expect(reopened.detachedPaths == [demo.path] && reopened.current === next)
            #expect(await reopened.save(next, in: fresh) == false)
            #expect(try await demo.git("show", ":\(demo.path)") == (commit ? "orchard\ngold\n" : "orchard\ngreen\n"))
        }
    }

    @Test func transientDiscoveryFailureRetainsStagedDraftOnlyInTheSameMerge() async throws {
        try await withConflict { demo, model in
            await model.saveAndStageResolvedConflict()
            let review = MergeReviewSession(model: model)
            let opened = try await load(review)
            opened.draft.edit(NSRange(location: 0, length: 0), replacingWith: "pink\n")
            await model.refreshStatusAndChanges { _ in throw MergeReviewError.locked }
            review.sync(with: model.mergeReviewState)
            #expect(model.mergeReviewState.refreshFailed && model.mergeReviewState.canReopen(demo.path))
            #expect(review.current === opened && review.hasDrafts && review.detachedPaths.isEmpty)
            await model.refreshStatusAndChanges()
            review.sync(with: model.mergeReviewState)
            #expect(!model.mergeReviewState.refreshFailed && review.canWrite(in: model.mergeReviewState))
            try #require(await review.save(opened, in: model))
            #expect(try await demo.git("show", ":\(demo.path)") == "pink\norchard\nviolet\n")
            try await demo.git("merge", "--abort")
            await model.refreshStatusAndChanges { _ in throw MergeReviewError.locked }
            #expect(!model.mergeReviewState.canReopen(demo.path) && !model.mergeReviewState.refreshFailed)
            #expect(!review.matches(model.mergeReviewState))
            review.sync(with: model.mergeReviewState)
            #expect(review.invalidated && review.files.isEmpty && review.current == nil)
        }
    }

    @Test func outsideEditsBlockReopenedSaveAndAllowExplicitReload() async throws {
        try await withConflict { demo, model in
            await model.saveAndStageResolvedConflict()
            let review = MergeReviewSession(model: model)
            let opened = try await load(review)
            opened.draft.edit(NSRange(location: 0, length: 0), replacingWith: "draft\n")
            let external = Data("orchard\nchanged outside\n".utf8)
            try external.write(to: demo.file)
            try await demo.git("add", "--", demo.path)
            let index = demo.root.appendingPathComponent(".git/index")
            let expected = try Data(contentsOf: index)
            #expect(await review.save(opened, in: model) == false)
            #expect(review.hasDrafts && opened.saveError != nil && review.current === opened)
            #expect(try Data(contentsOf: index) == expected)
            #expect(try Data(contentsOf: demo.file) == external)
            review.reload()
            let reloaded = try await load(review)
            #expect(Data(reloaded.draft.text.utf8) == external && !review.hasDrafts)
        }
    }

    private struct Demo {
        let root: URL
        let runner: GitRunner
        let path = "look [1] 🌱.txt"
        var file: URL { root.appendingPathComponent(path) }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: ["--literal-pathspecs"] + args, in: root.path).stdout
        }
    }

    private func reload(_ data: Data, in demo: Demo, model: RepositoryWorkspaceModel) async throws {
        try data.write(to: demo.file)
        model.loadConflictFile(for: try #require(model.selectedFile), force: true)
        try await waitForInlineLoad(model)
    }

    private func waitForInlineLoad(_ model: RepositoryWorkspaceModel) async throws {
        for _ in 0..<500 where model.isLoadingConflict { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isLoadingConflict)
    }

    private func withConflict(also otherPaths: [String] = [],
                              _ body: (Demo, RepositoryWorkspaceModel) async throws -> Void) async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ReviewDemo-\(UUID())")
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let root = home.appendingPathComponent("orchard")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        try #require(root.resolvingSymlinksInPath().path == root.path)
        let runner = GitRunner(environment: [
            "HOME": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid",
            "GIT_ALLOW_PROTOCOL": "", "GIT_SSH_COMMAND": "/usr/bin/false"
        ])
        let demo = Demo(root: root, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel").trimmingCharacters(in: .newlines)
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
        try #require(try await demo.git("remote").isEmpty)
        let paths = [demo.path] + otherPaths
        for color in ["blue", "gold", "green"] {
            if color == "gold" { try await demo.git("switch", "-c", "autumn") }
            if color == "green" { try await demo.git("switch", "main") }
            for path in paths {
                let file = root.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("orchard\n\(color)\n".utf8).write(to: file)
                try await demo.git("add", "--", path)
            }
            try await demo.git("commit", "-m", color)
        }
        let merge = try await runner.run(args: ["merge", "--no-edit", "autumn"], in: root.path, allowFailure: true)
        try #require(merge.exitCode == 1)
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: home.appendingPathComponent("Settings")))
        store.settings.autoRefreshEnabled = false
        let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Orchard", path: root.path), appStore: store)
        defer { model.stopWatching(); withExtendedLifetime(store) {} }
        await model.refreshStatusAndChanges()
        try #require(Set(model.conflictedFiles.map(\.path)) == Set(paths))
        if model.selectedFile?.path != demo.path {
            model.selectFile(try #require(model.conflictedFiles.first { $0.path == demo.path }), staged: false)
        }
        try await waitForInlineLoad(model)
        try #require(model.activeConflictFile?.totalConflictCount == 1)
        model.resolveAllConflictBlocks(with: .custom("violet"))
        try await body(demo, model)
    }
}
