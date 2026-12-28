import Foundation

extension GitService {
    enum BranchRenameError: LocalizedError {
        case busy, changed, occupied, invalidName, sameName, exists, configuration, locked
        case failed(String)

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
            case .sameName:
                return L10n.t("新分支名与原名相同。", "Enter a different branch name.")
            case .exists:
                return L10n.t("本地分支名已被占用，请使用其他名称。", "This local branch name is in use. Choose another name.")
            case .configuration:
                return L10n.t("新名称已有关联的 Git 分支配置，请使用其他名称。", "Git already has branch settings for this name. Choose another name.")
            case .locked:
                return L10n.t("Git 配置或 HEAD 已锁定，请稍后重试。", "Git configuration or HEAD is locked. Try again later.")
            case .failed(let detail):
                return L10n.t("Git 未能完成分支重命名。", "Git could not complete the branch rename.") + "\n" + detail
            }
        }
    }

    static func renameBranch(at path: String, branch: GitBranch, to newName: String,
                             runner: GitRunner = .shared) async throws {
        let oldName = branch.shortName
        guard !branch.isRemote, !branch.objectID.isEmpty, !oldName.isEmpty,
              !oldName.contains("\0"), !oldName.contains("\u{fffd}"), !oldName.contains("@{"),
              let gitDir = resolveGitDirectory(at: path) else { throw BranchRenameError.changed }
        guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !newName.contains("\0"), !newName.hasPrefix("-"), !newName.contains("@{") else {
            throw BranchRenameError.invalidName
        }
        guard oldName != newName else { throw BranchRenameError.sameName }
        // --branch can resolve checkout shortcuts. Accept only a literal, unchanged result.
        let check = try await runner.run(args: ["check-ref-format", "--branch", newName], in: path, allowFailure: true)
        guard check.succeeded, check.stdout.utf8.elementsEqual("\(newName)\n".utf8) else {
            throw BranchRenameError.invalidName
        }

        // Git renames the ref before rewriting HEAD and config. Avoid predictable partial moves
        // and merging unrelated settings left behind by a previously deleted branch.
        let common = resolveGitCommonDirectory(gitDirectory: gitDir)
        guard !FileManager.default.fileExists(atPath: common + "/config.lock"),
              !branch.isCurrent || !FileManager.default.fileExists(atPath: gitDir + "/HEAD.lock") else {
            throw BranchRenameError.locked
        }
        let keys = try await runner.run(args: ["config", "--null", "--name-only", "--get-regexp", #"^branch\."#],
                                        in: path, allowFailure: true)
        guard keys.succeeded || keys.exitCode == 1 else { throw BranchRenameError.configuration }
        if keys.stdout.split(separator: "\0").contains(where: { key in
            guard let dot = key.lastIndex(of: ".") else { return false }
            return key[..<dot] == "branch.\(newName)"
        }) { throw BranchRenameError.configuration }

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

        let refs = try await runner.run(
            args: ["for-each-ref", "--count=2", "--format=%(refname)%00%(objectname)%00%(symref)%00%(HEAD)",
                   "--", oldRef, newRef], in: path
        )
        let lines = refs.stdout.split(separator: "\n")
        guard lines.count <= 1 else { throw BranchRenameError.exists }
        let expected = "\(oldRef)\0\(branch.objectID)\0\0\(branch.isCurrent ? "*" : " ")\n"
        guard refs.stdout.utf8.elementsEqual(expected.utf8) else { throw BranchRenameError.changed }
        guard operationInProgress(at: path) == nil else { throw BranchRenameError.busy }
        try Task.checkCancellation()
        let result = try await runner.run(args: ["branch", "-m", "--", oldName, newName], in: path, allowFailure: true)
        guard result.succeeded else {
            throw BranchRenameError.failed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
