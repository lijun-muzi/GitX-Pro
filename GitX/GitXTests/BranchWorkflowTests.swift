import Foundation
import Testing
@testable import GitX

struct BranchWorkflowTests {
    private func branch(_ name: String, remote: Bool = false, current: Bool = false) -> GitBranch {
        GitBranch(name: name, shortName: name, isRemote: remote, isCurrent: current, upstream: nil,
                  ahead: 1, behind: 2, lastCommitHash: "", lastCommitSubject: "", lastCommitDate: nil)
    }

    @Test func treeKeepsFullNamesAndGroupsNonAdjacentSiblings() {
        let current = branch("feature/team/支付", current: true)
        let branches = [current, branch("develop"), branch("feature/other/支付"), branch("feature/team/api")]
        let parents = BranchTreeRow.ancestors(of: current.name)
        #expect(parents == ["feature", "feature/team"])
        let rows = BranchTreeRow.visibleRows(branches, expanded: Set(parents))
        #expect(rows.map(\.title) == ["feature", "team", "支付", "api", "other", "develop"])
        #expect(rows.map(\.depth) == [0, 1, 2, 2, 1, 0])
        #expect(rows[2].branch == current)
        #expect(BranchTreeRow.visibleRows(branches, expanded: ["feature/team"]).map(\.title) == ["feature", "develop"])
    }

    @Test func remoteTreeSeparatesRemotesAndDuplicateLeafNames() {
        let refs = ["origin/feature/account", "upstream/feature/account"].map { branch($0, remote: true) }
        let rows = BranchTreeRow.visibleRows(refs, expanded: ["origin", "origin/feature", "upstream", "upstream/feature"])
        #expect(rows.compactMap(\.branch) == refs)
        #expect(Set(rows.map(\.id)).count == 6)
    }

    @Test func drawerRespectsAvailableSpace() {
        #expect(WorkspaceLayoutMetrics.clampedRefDrawerWidth(90, workspaceWidth: 1100) == 172)
        #expect(WorkspaceLayoutMetrics.clampedRefDrawerWidth(510, workspaceWidth: 1100) == 510)
        let narrow = WorkspaceLayoutMetrics.clampedRefDrawerWidth(510, workspaceWidth: 720)
        #expect(720 - narrow - WorkspaceLayoutMetrics.refDrawerLeadingPadding >= 461)
    }

    @Test func flowCreatesMissingBranchesAndPreservesExistingTipsAndWorktree() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            let defaults = GitFlowConfiguration.defaults(for: try await GitService.branches(at: path))
            #expect(defaults.production == "main")
            try await git.run(args: ["config", "gitflow.prefix.support", "maintenance/"], in: path)
            try await git.run(args: ["checkout", "-b", "feature/in-progress"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "work"], in: path)
            let file = URL(fileURLWithPath: path).appendingPathComponent("dirty.txt")
            try "pending".write(to: file, atomically: true, encoding: .utf8)
            let config = try await GitService.gitFlowConfiguration(at: path, defaults: defaults)
            #expect(config.support == "maintenance/")
            try await GitService.initializeGitFlow(at: path, config: config)
            let tag = try await git.run(args: ["config", "--local", "--get", "gitflow.prefix.versiontag"], in: path)
            #expect(tag.stdout == "\n")
            let base = try await git.run(args: ["rev-parse", "main"], in: path)
            let dev = try await git.run(args: ["rev-parse", "develop"], in: path)
            #expect(base.stdout == dev.stdout)
            let current = try await git.run(args: ["branch", "--show-current"], in: path)
            #expect(current.stdout == "feature/in-progress\n")
            #expect(try String(contentsOf: file, encoding: .utf8) == "pending")

            try await git.run(args: ["branch", "-f", "develop", "HEAD"], in: path)
            var custom = config
            custom.feature = "work/team/"
            custom.versionTag = "v"
            try await GitService.initializeGitFlow(at: path, config: custom)
            let saved = try await GitService.gitFlowConfiguration(at: path, defaults: .init())
            #expect(saved == custom)
            let updated = try await git.run(args: ["rev-parse", "develop"], in: path)
            #expect(updated.stdout != base.stdout)
        }
    }

    @Test func flowUsesFetchedRemoteTipAndCreatesCustomProductionBranch() async throws {
        try await withRepository { path in
            let git = GitRunner.shared
            try await git.run(args: ["update-ref", "refs/remotes/origin/integration", "HEAD"], in: path)
            try await git.run(args: ["commit", "--allow-empty", "-m", "newer"], in: path)
            let config = GitFlowConfiguration(production: "prod", development: "integration")
            try await GitService.initializeGitFlow(at: path, config: config)
            let tips = try await git.run(args: ["rev-parse", "prod", "HEAD", "integration", "HEAD~1"], in: path)
            let hashes = tips.stdout.split(separator: "\n")
            #expect(hashes[0] == hashes[1])
            #expect(hashes[2] == hashes[3])
        }
    }

    @Test func flowRejectsBadInputAndRefConflictsWithoutPartialWrites() async throws {
        try await withRepository { path in
            let file = URL(fileURLWithPath: path).appendingPathComponent(".git/config")
            let original = try Data(contentsOf: file)
            for config in [
                GitFlowConfiguration(production: "same", development: "same"),
                GitFlowConfiguration(development: "bad..ref"),
                GitFlowConfiguration(feature: "bad space/"),
                GitFlowConfiguration(versionTag: "?"),
                GitFlowConfiguration(production: "prod", development: "main/conflict")
            ] {
                await #expect(throws: (any Error).self) {
                    try await GitService.initializeGitFlow(at: path, config: config)
                }
                #expect(try Data(contentsOf: file) == original)
                #expect(!FileManager.default.fileExists(atPath: file.path + ".lock"))
                let branches = try await GitService.branches(at: path)
                #expect(branches.map(\.name) == ["main"])
            }
        }
    }

    @Test func flowRespectsExistingConfigLock() async throws {
        try await withRepository { path in
            let lock = URL(fileURLWithPath: path).appendingPathComponent(".git/config.lock")
            try "another writer".write(to: lock, atomically: true, encoding: .utf8)
            await #expect(throws: (any Error).self) {
                try await GitService.initializeGitFlow(at: path, config: .init(production: "main"))
            }
            #expect(try String(contentsOf: lock, encoding: .utf8) == "another writer")
            let branches = try await GitService.branches(at: path)
            #expect(branches.map(\.name) == ["main"])
        }
    }

    @Test func linkedWorktreeUsesSharedFlowConfig() async throws {
        try await withRepository { path in
            let linked = URL(fileURLWithPath: path).appendingPathComponent("linked").path
            try await GitRunner.shared.run(args: ["worktree", "add", "--detach", linked], in: path)
            let config = GitFlowConfiguration(production: "main", development: "dev", versionTag: "r")
            try await GitService.initializeGitFlow(at: linked, config: config)
            let saved = try await GitService.gitFlowConfiguration(at: path, defaults: .init())
            #expect(saved == config)
        }
    }

    private func withRepository(_ body: (String) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("GitX Flow \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitRunner.shared
        try await git.run(args: ["init", "-b", "main"], in: root.path)
        try await git.run(args: ["config", "user.name", "Tester"], in: root.path)
        try await git.run(args: ["config", "user.email", "tester@example.com"], in: root.path)
        try await git.run(args: ["commit", "--allow-empty", "-m", "initial"], in: root.path)
        try await body(root.path)
    }
}
