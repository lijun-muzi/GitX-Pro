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

    private func withConflict(_ body: (Demo, RepositoryWorkspaceModel) async throws -> Void) async throws {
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
        for color in ["blue", "gold", "green"] {
            if color == "gold" { try await demo.git("switch", "-c", "autumn") }
            if color == "green" { try await demo.git("switch", "main") }
            try Data("orchard\n\(color)\n".utf8).write(to: demo.file)
            try await demo.git("add", "--", demo.path)
            try await demo.git("commit", "-m", color)
        }
        let merge = try await runner.run(args: ["merge", "--no-edit", "autumn"], in: root.path, allowFailure: true)
        try #require(merge.exitCode == 1)
        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: home.appendingPathComponent("Settings")))
        store.settings.autoRefreshEnabled = false
        let model = RepositoryWorkspaceModel(repository: SavedRepository(name: "Orchard", path: root.path), appStore: store)
        defer { model.stopWatching(); withExtendedLifetime(store) {} }
        await model.refreshStatusAndChanges()
        try #require(model.conflictedFiles.map(\.path) == [demo.path])
        try await waitForInlineLoad(model)
        try #require(model.activeConflictFile?.totalConflictCount == 1)
        model.resolveAllConflictBlocks(with: .custom("violet"))
        try await body(demo, model)
    }
}
