import Foundation

/// The user confirms these specific local tips and, optionally, one exact upstream.
struct BranchDeletionPlan: Identifiable, Sendable {
    enum Request { case branch(GitBranch), merged }
    enum Scope { case local, localAndRemote }

    fileprivate struct Local: Equatable, Sendable {
        let name: String
        let tip: String
        let upstream: String
        let remote: String
        let remoteRef: String
    }

    fileprivate struct Remote: Equatable, Sendable {
        let tip: String
        let destination: String
    }

    let id = UUID()
    let path: String
    let isCleanup: Bool
    fileprivate let locals: [Local]
    fileprivate let remote: Remote?

    var names: [String] { locals.map(\.name) }
    func allowsForceDeletion(in scope: Scope) -> Bool {
        scope == .local && !isCleanup && locals.count == 1
    }

    var remoteName: String? {
        guard remote != nil, let local = locals.first else { return nil }
        return local.remote + "/" + local.remoteRef.dropFirst("refs/heads/".count)
    }
}

extension GitService {
    struct BranchDeletionError: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        static var changed: Self {
            Self(message: L10n.t(
                "分支已变化、已被工作树检出或无法确认上游。请刷新后重新确认。",
                "The branch changed, is checked out, or its upstream could not be verified. Refresh and confirm again."
            ))
        }
    }

    // Resolve real ref names, including tracking aliases and nonstandard fetch refspecs.
    // A cleanup preview omits all checked-out branches, including linked worktrees.
    private static func deletionCandidates(at path: String, name: String?) async throws -> [BranchDeletionPlan.Local] {
        let format = [
            "%(refname)", "%(objectname)", "%(upstream)", "%(upstream:remotename)", "%(upstream:remoteref)",
            "%(symref)", "%(if)%(worktreepath)%(then)busy%(end)", "%(HEAD)"
        ].joined(separator: "%09")
        var args = ["for-each-ref", "--format=\(format)"]
        if let name {
            args.append("refs/heads/\(name)")
        } else {
            args += ["--merged=HEAD", "refs/heads"]
        }
        let result = try await GitRunner.shared.run(args: args, in: path)
        return result.stdout.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 8, fields[5].isEmpty, fields[6].isEmpty, fields[7] != "*" else { return nil }
            let branch = String(fields[0].dropFirst("refs/heads/".count))
            if let name {
                guard branch == name else { return nil }
            } else if ["main", "master", "develop"].contains(branch) {
                return nil
            }
            return .init(name: branch, tip: fields[1], upstream: fields[2], remote: fields[3], remoteRef: fields[4])
        }
    }

    /// Only inspect local metadata. A missing upstream must never fall back to origin/<local name>.
    private static func deletionUpstream(at path: String, local: BranchDeletionPlan.Local) async throws -> BranchDeletionPlan.Remote? {
        guard local.upstream.hasPrefix("refs/remotes/"), local.remoteRef.hasPrefix("refs/heads/"),
              !local.remote.isEmpty, local.remote != "." else { return nil }
        let git = GitRunner.shared
        let tracking = try await git.run(
            args: ["for-each-ref", "--format=%(refname)%09%(objectname)%09%(symref)", local.upstream], in: path
        )
        let fields = tracking.stdout.split(separator: "\n").first?.split(separator: "\t", omittingEmptySubsequences: false)
        guard let fields, fields.count == 3, fields[0] == local.upstream, fields[2].isEmpty else { return nil }
        let merges = try await git.run(args: ["config", "--get-all", "branch.\(local.name).merge"], in: path)
        guard merges.stdout == local.remoteRef + "\n" else { return nil }
        // Never fan a deletion out to multiple push URLs or a different push repository.
        let fetch = try await git.run(args: ["remote", "get-url", "--", local.remote], in: path)
        let push = try await git.run(args: ["remote", "get-url", "--push", "--all", "--", local.remote], in: path)
        guard push.stdout == fetch.stdout, push.stdout.split(separator: "\n").count == 1 else { return nil }
        return .init(tip: String(fields[1]), destination: push.stdout)
    }

    static func branchDeletionPlan(at path: String, for request: BranchDeletionPlan.Request) async throws -> BranchDeletionPlan {
        switch request {
        case .branch(let branch):
            guard !branch.isCurrent, !branch.isRemote,
                  let local = try await deletionCandidates(at: path, name: branch.shortName).first,
                  local.tip.hasPrefix(branch.lastCommitHash) else { throw BranchDeletionError.changed }
            let remote = try? await deletionUpstream(at: path, local: local)
            return .init(path: path, isCleanup: false, locals: [local], remote: remote)
        case .merged:
            let locals = try await deletionCandidates(at: path, name: nil)
            return .init(path: path, isCleanup: true, locals: locals, remote: nil)
        }
    }

    static func deleteBranches(
        _ plan: BranchDeletionPlan, scope: BranchDeletionPlan.Scope, force: Bool = false
    ) async throws {
        guard let first = plan.locals.first, !force || plan.allowsForceDeletion(in: scope) else {
            throw BranchDeletionError.changed
        }
        let path = plan.path
        let current = try await deletionCandidates(at: path, name: plan.isCleanup ? nil : first.name)
        guard current == plan.locals else { throw BranchDeletionError.changed }
        let git = GitRunner.shared
        if scope == .localAndRemote {
            guard !plan.isCleanup, let remote = plan.remote,
                  try await deletionUpstream(at: path, local: first) == remote else { throw BranchDeletionError.changed }
            // A detached HEAD is not a lasting reference once the user switches branches.
            let head = try await git.run(args: ["symbolic-ref", "--quiet", "HEAD"], in: path, allowFailure: true)
            let currentRef = head.stdout.trimmingCharacters(in: .newlines)
            guard head.succeeded, currentRef.hasPrefix("refs/heads/"), currentRef != "refs/heads/\(first.name)" else {
                throw BranchDeletionError(message: L10n.t(
                    "请先切换到已合入这些提交的本地分支，再同时删除本地和远程分支。",
                    "Switch to a local branch containing these commits before deleting both branches."
                ))
            }
            // branch -d can accept a tip merged only into its upstream. Do not remove both copies in that case.
            for tip in Set([first.tip, remote.tip]) {
                let merged = try await git.run(args: ["merge-base", "--is-ancestor", tip, currentRef], in: path, allowFailure: true)
                guard merged.succeeded else {
                    throw BranchDeletionError(message: L10n.t(
                        "本地或远程分支有提交尚未合入当前分支，已取消删除。",
                        "The current branch does not contain all local and remote commits. Nothing was deleted."
                    ))
                }
            }
            // Keep the local branch when the server rejects deletion. Pin the lease to the preview, not a later fetch.
            let result = try await git.run(args: [
                "push", "--no-follow-tags", "--recurse-submodules=no",
                "--force-with-lease=\(first.remoteRef):\(remote.tip)", "--", first.remote, ":\(first.remoteRef)"
            ], in: path, allowFailure: true)
            guard result.succeeded else {
                throw BranchDeletionError(message: L10n.t(
                    "未能确认远程分支删除成功，已保留本地分支。请抓取后检查远端状态和权限。",
                    "Remote deletion could not be confirmed. The local branch was kept. Fetch and check the remote and your permissions."
                ))
            }
            do {
                let local = try await deletionCandidates(at: path, name: first.name).first
                guard local == first else { throw BranchDeletionError.changed }
                try await deleteBranch(at: path, name: first.name)
            } catch {
                throw BranchDeletionError(message: L10n.t(
                    "远程分支已删除，本地分支 \(first.name) 未能删除。请刷新后检查。",
                    "The remote branch was deleted, but local branch \(first.name) could not be deleted. Refresh to check it."
                ))
            }
        } else if plan.isCleanup {
            try await git.run(args: ["branch", "-d", "--"] + plan.names, in: path)
        } else {
            try await deleteBranch(at: path, name: first.name, force: force)
        }
    }
}
