import Foundation
import Testing
@testable import GitX

@MainActor
struct MergeReviewWorkspaceTests {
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
        for _ in 0..<300 where model.isLoadingConflict { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.activeConflictFile?.totalConflictCount == 1)
        model.resolveAllConflictBlocks(with: .custom("violet"))
        try await body(demo, model)
    }
}
