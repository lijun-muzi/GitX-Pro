import Foundation

extension GitService {
    private static func prepareGitFlow(at path: String, config: GitFlowConfiguration) async throws {
        let saved = try await gitFlowState(at: path, defaults: .init())
        guard saved.initialized, saved.config == config else {
            throw GitFlowError(message: L10n.t("Git Flow 配置已变化，请重新打开。", "Git Flow settings changed. Reopen Git Flow."))
        }
        try await validateGitFlow(at: path, config: config)
        let status = try await GitRunner.shared.run(args: ["status", "--porcelain", "--untracked-files=normal"], in: path)
        guard operationInProgress(at: path) == nil, status.stdout.isEmpty else {
            throw GitFlowError(message: L10n.t("请先结束正在进行的 Git 操作，并提交或贮藏工作区变更。", "Complete any Git operation and commit or stash your changes first."))
        }
    }

    static func startGitFlow(at path: String, config: GitFlowConfiguration, kind: GitFlowKind, name: String) async throws {
        let git = GitRunner.shared
        guard GitFlowBranch(name, config: config)?.kind == kind, !name.contains("\0") else {
            throw GitFlowError(message: L10n.t("请填写有效的分支名称。", "Enter a valid branch name."))
        }
        try await prepareGitFlow(at: path, config: config)
        let check = try await git.run(args: ["check-ref-format", "--branch", name], in: path, allowFailure: true)
        guard check.succeeded, check.stdout == name + "\n" else {
            throw GitFlowError(message: L10n.t("分支名无效。", "Invalid branch name."))
        }
        let base = kind.base(in: config)
        try await git.run(args: ["switch", "--no-overwrite-ignore", "--no-track", "-c", name, "refs/heads/\(base)"], in: path)
    }

    /// A nil tag message skips tagging. An empty message uses the default annotation.
    static func finishGitFlow(at path: String, config: GitFlowConfiguration, name: String,
                              tagMessage: String?, deleteBranch: Bool, pushTo remote: String?) async throws {
        let git = GitRunner.shared
        guard let branch = GitFlowBranch(name, config: config), !name.contains("\0") else {
            throw GitFlowError(message: L10n.t("请选择 Git Flow 分支。", "Select a Git Flow branch."))
        }
        try await prepareGitFlow(at: path, config: config)
        let affected = [name] + branch.targets
        let worktrees = try await worktrees(at: path)
        if let other = worktrees.first(where: { !$0.isCurrent && affected.contains($0.branch ?? "") }) {
            throw GitFlowError(message: L10n.t("分支已在其他工作树检出：\(other.abbreviatedPath)", "Branch checked out in another worktree: \(other.abbreviatedPath)"))
        }
        // Resolve all local heads before switching, without guessing remote branches or tags.
        func tip(_ branch: String) async throws -> String {
            let result = try await git.run(args: ["show-ref", "--verify", "--hash", "refs/heads/\(branch)"], in: path, allowFailure: true)
            guard result.succeeded else {
                throw GitFlowError(message: L10n.t("本地分支 \(branch) 不存在，请检查 Git Flow 设置。", "Local branch \(branch) is missing. Check Git Flow settings."))
            }
            return result.stdout.trimmingCharacters(in: .newlines)
        }
        let source = try await tip(name)
        for target in branch.targets { _ = try await tip(target) }
        let tag = tagMessage == nil ? nil : branch.versionTag
        if let tag {
            let ref = "refs/tags/\(tag)"
            let valid = try await git.run(args: ["check-ref-format", ref], in: path, allowFailure: true)
            let existing = try await git.run(args: ["show-ref", "--verify", "--quiet", ref], in: path, allowFailure: true)
            guard valid.succeeded, !tag.hasPrefix("-"), existing.exitCode == 1 else {
                throw GitFlowError(message: L10n.t("标签 \(tag) 无效或已存在。", "Tag \(tag) is invalid or already exists."))
            }
        }
        if let remote {
            let available = try await remotes(at: path)
            guard available.contains(where: { $0.name == remote }) else {
                throw GitFlowError(message: L10n.t("请选择有效的远程仓库。", "Select a valid remote."))
            }
        }

        // Keep Git's normal conflict resolution and hooks. Never tag, push or delete after a failed merge.
        var completed: [String] = []
        do {
            for target in branch.targets {
                try await git.run(args: ["switch", "--no-guess", "--no-overwrite-ignore", "--", target], in: path)
                try await git.run(args: ["merge", "--no-ff", "--no-edit", "--no-overwrite-ignore", "--no-autostash",
                                         "-m", "Merge branch '\(name)' into \(target)", source], in: path)
                try await git.run(args: ["merge-base", "--is-ancestor", source, "refs/heads/\(target)"], in: path)
                completed.append(target)
            }
            if let tag, let message = tagMessage?.trimmingCharacters(in: .whitespacesAndNewlines) {
                try await git.run(args: ["tag", "-a", "-m", message.isEmpty ? "Finish \(name)" : message,
                                         "--", tag, "refs/heads/\(config.production)"], in: path)
                completed.append(tag)
            }
            if let remote {
                var refs = branch.targets.map { "refs/heads/\($0)" }
                if let tag { refs.append("refs/tags/\(tag)") }
                try await git.run(args: ["push", "--atomic", "--no-follow-tags", "--", remote] + refs.map { "\($0):\($0)" }, in: path)
                completed.append(remote)
            }
            if deleteBranch {
                guard try await tip(name) == source else {
                    throw GitFlowError(message: L10n.t("源分支已变化，已保留。", "Source branch changed and was kept."))
                }
                try await git.run(args: ["branch", "-d", "--", name], in: path)
            }
        } catch {
            let done = completed.joined(separator: ", ")
            let progress = done.isEmpty ? "" : L10n.t("已处理 \(done)。", "Completed \(done). ")
            throw GitFlowError(message: progress + L10n.t("已保留 \(name)。", "Kept \(name). ") + error.localizedDescription)
        }
    }
}
