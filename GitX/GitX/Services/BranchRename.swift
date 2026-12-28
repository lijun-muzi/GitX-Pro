import Foundation

extension GitService {
    enum BranchRenameError: LocalizedError {
        case busy, changed, occupied, invalidName, sameName, exists, pathConflict, configuration, externalTracking, locked
        case unreadableConfiguration, nameEncoding, failed(String)

        var errorDescription: String? {
            switch self {
            case .busy:
                return L10n.t("请先完成当前 Git 操作。", "Finish the current Git operation first.")
            case .changed:
                return L10n.t("本地分支或工作树已变化，请刷新后重新选择。", "The local branch or worktree changed. Refresh and select it again.")
            case .occupied:
                return L10n.t("分支已在其他工作树检出，请前往该工作树重命名。", "This branch is checked out in another worktree. Rename it there.")
            case .invalidName:
                return L10n.t("请输入有效的 Git 分支名。", "Enter a valid Git branch name.")
            case .nameEncoding:
                return L10n.t("当前 Git 环境无法完整保留此分支名的字符编码，请更换名称。未执行重命名。",
                              "This Git environment cannot preserve the exact encoding of this branch name. Choose another name. Nothing was renamed.")
            case .sameName:
                return L10n.t("新分支名与原名相同。", "Enter a different branch name.")
            case .exists:
                return L10n.t("本地分支名已被占用，请使用其他名称。", "This local branch name is in use. Choose another name.")
            case .pathConflict:
                return L10n.t("新名称与已有本地分支的路径冲突，分支和分支目录不能同名。",
                              "The new name conflicts with a local branch path. A branch and a branch folder cannot share a name.")
            case .configuration:
                return L10n.t("新名称已有关联的 Git 分支配置，请使用其他名称。", "Git already has branch settings for this name. Choose another name.")
            case .unreadableConfiguration:
                return L10n.t("无法核对 Git 分支配置，已取消重命名。", "Could not verify the Git branch settings. The branch was left unchanged.")
            case .externalTracking:
                return L10n.t("此分支的上游或推送设置来自仓库公共配置以外。Git 无法随分支改名迁移这些设置，已取消重命名。",
                              "This branch has upstream or push settings outside the shared repository config. Git cannot move them during a rename, so the branch was left unchanged.")
            case .locked:
                return L10n.t("Git 配置或 HEAD 已锁定，请稍后重试。", "Git configuration or HEAD is locked. Try again later.")
            case .failed(let detail):
                return L10n.t("Git 未能完成分支重命名。", "Git could not complete the branch rename.") + "\n" + detail
            }
        }
    }

    static func renameBranch(at path: String, branch: GitBranch, to newName: String,
                             syncRemote: BranchRenameRemotePlan? = nil,
                             runner: GitRunner = .shared) async throws {
        try await validateBranchRename(at: path, branch: branch, to: newName, runner: runner)
        if let plan = syncRemote {
            try await renameWithUpstream(at: path, branch: branch, to: newName, plan: plan, runner: runner)
        } else {
            try await moveLocalBranch(at: path, from: branch.shortName, to: newName, runner: runner)
        }
    }

    static func validateBranchRename(at path: String, branch: GitBranch, to newName: String,
                                     runner: GitRunner) async throws {
        let oldName = branch.shortName
        guard !branch.isRemote, !branch.objectID.isEmpty, !oldName.isEmpty,
              !oldName.contains("\0"), !oldName.contains("\u{fffd}"), !oldName.contains("@{"),
              let gitDir = resolveGitDirectory(at: path) else { throw BranchRenameError.changed }
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !newName.contains("\0"), !newName.hasPrefix("-"), !newName.contains("@{") else {
            throw BranchRenameError.invalidName
        }
        guard oldName != newName else { throw BranchRenameError.sameName }
        try await checkRenameSpelling(at: path, name: newName, runner: runner)

        // Git renames the ref before rewriting HEAD and config. Avoid predictable partial moves.
        let common = resolveGitCommonDirectory(gitDirectory: gitDir)
        guard !FileManager.default.fileExists(atPath: common + "/config.lock"),
              !FileManager.default.fileExists(atPath: common + "/refs/heads/\(oldName).lock"),
              !FileManager.default.fileExists(atPath: common + "/refs/heads/\(newName).lock"),
              !branch.isCurrent || !FileManager.default.fileExists(atPath: gitDir + "/HEAD.lock") else {
            throw BranchRenameError.locked
        }
        try await checkRenameConfig(at: path, common: common, from: oldName, to: newName, runner: runner)

        let oldRef = "refs/heads/\(oldName)"
        let newRef = "refs/heads/\(newName)"
        // A dangling symbolic destination is absent from for-each-ref, but -m can replace it.
        let symbolic = try await runner.run(args: ["symbolic-ref", "--quiet", "--no-recurse", "--", newRef],
                                            in: path, allowFailure: true)
        guard symbolic.exitCode == 1 else { throw BranchRenameError.exists }

        let checkouts = try await worktrees(at: path, runner: runner)
        guard let current = checkouts.first(where: \.isCurrent), !current.isBare,
              (current.branch == oldName) == branch.isCurrent else { throw BranchRenameError.changed }
        guard !checkouts.contains(where: { !$0.isCurrent && $0.branch == oldName }) else {
            throw BranchRenameError.occupied
        }
        guard !checkouts.contains(where: { $0.branch == newName }) else { throw BranchRenameError.exists }
        if checkouts.count > 1 {
            for dir in try await otherWorktreeConfigDirs(at: path, gitDir: gitDir, common: common, runner: runner) {
                try await checkRenameConfig(at: path, common: common, from: oldName, to: newName,
                                            runner: runner, worktreeDir: dir)
            }
        }

        // Include ancestors of the destination. The source itself can move to or from a subpath.
        let destinationRoot = "refs/heads/" + newName.prefix { $0 != "/" }
        let refs = try await runner.run(
            args: ["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)%00%(HEAD)",
                   "--", oldRef, destinationRoot], in: path
        )
        let expected = "\(oldRef)\0\(branch.objectID)\0\0\(branch.isCurrent ? "*" : " ")"
        var verified = false
        for line in refs.stdout.split(separator: "\n") {
            let ref = line.prefix { $0 != "\0" }
            if ref == oldRef {
                guard line.utf8.elementsEqual(expected.utf8) else { throw BranchRenameError.changed }
                verified = true
            } else if ref == newRef {
                throw BranchRenameError.exists
            } else if ref.hasPrefix(newRef + "/") || newRef.hasPrefix(ref + "/") {
                throw BranchRenameError.pathConflict
            }
        }
        guard verified else { throw BranchRenameError.changed }
        guard operationInProgress(at: path) == nil else { throw BranchRenameError.busy }
    }

    private static func checkRenameSpelling(at path: String, name: String, runner: GitRunner) async throws {
        let args = ["check-ref-format", "--branch", name]
        // check-ref-format can read a global setting without the repository override.
        // Inspect raw argv first, then apply only the effective mode below.
        let check = try await runner.run(args: ["-c", "core.precomposeUnicode=false"] + args,
                                         in: path, allowFailure: true)
        let expected = name + "\n"
        // Reject invalid names and shortcut expansion before considering Unicode equivalence.
        guard check.succeeded, check.stdout == expected else { throw BranchRenameError.invalidName }
        let exact = check.stdout.utf8.elementsEqual(expected.utf8)
        if exact && name.utf8.elementsEqual(name.precomposedStringWithCanonicalMapping.utf8) { return }

        // macOS Process can decompose argv. Unlike branch and push, check-ref-format does
        // not automatically read the repository's precomposition setting. Model the same
        // conversion explicitly and still require the exact bytes the user confirmed.
        let mode = try await runner.run(args: ["config", "--bool", "--get", "core.precomposeUnicode"],
                                        in: path, allowFailure: true)
        if mode.succeeded, mode.stdout == "false\n", exact { return }
        guard mode.succeeded, mode.stdout == "true\n" else { throw BranchRenameError.nameEncoding }
        let recheck = try await runner.run(args: ["-c", "core.precomposeUnicode=true"] + args,
                                           in: path, allowFailure: true)
        guard recheck.succeeded, recheck.stdout.utf8.elementsEqual(expected.utf8) else {
            throw BranchRenameError.nameEncoding
        }
    }

    static func moveLocalBranch(at path: String, from oldName: String, to newName: String,
                                runner: GitRunner) async throws {
        try Task.checkCancellation()
        let result = try await runner.run(args: ["branch", "-m", "--", oldName, newName], in: path, allowFailure: true)
        guard result.succeeded else {
            throw BranchRenameError.failed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // A worktree can have settings even for a branch that isn't checked out anywhere.
    // Only inspect Git's admin directories, without entering any other working copy.
    static func otherWorktreeConfigDirs(at path: String, gitDir: String, common: String,
                                        runner: GitRunner) async throws -> [String] {
        let linked = common + "/worktrees"
        guard FileManager.default.fileExists(atPath: linked) else { return [] }
        let enabled = try await runner.run(
            args: ["config", "--local", "--bool", "--default=false", "--get", "extensions.worktreeConfig"],
            in: path, allowFailure: true
        )
        guard enabled.succeeded else { throw BranchRenameError.unreadableConfiguration }
        guard enabled.stdout == "true\n" else { return [] }
        let files = FileManager.default
        guard let ids = try? files.contentsOfDirectory(atPath: linked) else {
            throw BranchRenameError.unreadableConfiguration
        }
        let current = WorktreePathHelper.canonicalPath(gitDir)
        return ([common] + ids.map { linked + "/" + $0 }).filter {
            $0 != current && files.fileExists(atPath: $0 + "/config.worktree")
        }
    }

    // branch -m only rewrites the shared config. Request origin/key pairs, never values.
    static func checkRenameConfig(at path: String, common: String, from oldName: String,
                                  to newName: String?, runner: GitRunner, worktreeDir: String? = nil) async throws {
        let config = worktreeDir.map { ["--git-dir=\($0)", "config", "--worktree", "--includes"] } ?? ["config"]
        let keys = try await runner.run(
            args: config + ["--null", "--show-origin", "--name-only", "--get-regexp", #"^branch\."#],
            in: path, allowFailure: true
        )
        guard keys.succeeded || keys.exitCode == 1 else { throw BranchRenameError.unreadableConfiguration }
        let shared = WorktreePathHelper.canonicalPath(common + "/config")
        let base = URL(fileURLWithPath: path, isDirectory: true)
        var fields = keys.stdout.split(separator: "\0").makeIterator()
        while let origin = fields.next() {
            guard let key = fields.next(), let dot = key.lastIndex(of: ".") else {
                throw BranchRenameError.unreadableConfiguration
            }
            let section = key[..<dot]
            if let newName, section == "branch.\(newName)" { throw BranchRenameError.configuration }
            guard section == "branch.\(oldName)",
                  ["remote", "merge", "pushremote"].contains(key[key.index(after: dot)...]) else { continue }
            guard origin.hasPrefix("file:") else { throw BranchRenameError.externalTracking }
            let file = URL(fileURLWithPath: String(origin.dropFirst("file:".count)), relativeTo: base)
            guard WorktreePathHelper.canonicalPath(file.path) == shared else { throw BranchRenameError.externalTracking }
        }
    }
}
