import Foundation

/// Only these two names are for display. The remaining fields bind confirmation to the preview.
struct BranchRenameRemotePlan: Equatable, Sendable, CustomStringConvertible {
    let remoteName: String
    let oldName: String
    fileprivate let path: String
    fileprivate let localName: String
    fileprivate let localTip: String
    fileprivate let isCurrent: Bool
    let endpointID: String
    let remoteTip: String

    var description: String { "\(remoteName)/\(oldName)" }
    var oldRef: String { "refs/heads/" + oldName }
}

/// Retrying a push after a lost reply or a partial local update is unsafe.
enum BranchRenameRecoveryError: LocalizedError {
    case unknown, remoteOnly, localUnverified, upstreamUnverified

    var errorDescription: String? {
        switch self {
        case .unknown:
            return L10n.t("无法确认远程改名结果，未执行本地改名。请关闭窗口，抓取并核对远程新旧分支后再操作。",
                          "The remote outcome is unknown. Local rename was not attempted. Close this window, fetch and check both remote names before continuing.")
        case .remoteOnly:
            return L10n.t("远程已改名，本地状态发生变化，未执行本地改名。请关闭窗口，抓取后核对本地分支和上游。",
                          "The remote was renamed. Local state changed, so local rename was skipped. Close this window, fetch and check the local branch and upstream.")
        case .localUnverified:
            return L10n.t("远程已改名，无法确认本地改名是否完成。请关闭窗口，刷新并核对本地分支名和上游。",
                          "The remote was renamed. Local rename could not be confirmed. Close this window, refresh and check the local name and upstream.")
        case .upstreamUnverified:
            return L10n.t("远程和本地分支已改名，但无法确认新上游。请关闭窗口，抓取并核对分支跟踪设置。",
                          "Both branches were renamed, but the new upstream could not be confirmed. Close this window, fetch and check branch tracking.")
        }
    }
}

extension GitService {
    enum RenameRemoteError: LocalizedError {
        case unsafe, shared, changed, protected, exists, nameEncoding, unavailable, rejected

        var errorDescription: String? {
            switch self {
            case .unsafe:
                return L10n.t("无法确认唯一且安全的远程上游，请检查跟踪、推送地址和分支映射。",
                              "Cannot verify one safe upstream. Check tracking, push URLs and branch mappings.")
            case .shared:
                return L10n.t("其他本地分支也在跟踪该远程分支，不能同步改名。",
                              "Another local branch tracks the same upstream. Remote rename is unavailable.")
            case .changed:
                return L10n.t("分支、上游提交或远端配置已变化，请抓取后重新确认。",
                              "The branch, upstream tip or remote settings changed. Fetch and confirm again.")
            case .protected:
                return L10n.t("无法排除远程默认分支，已停止同步。请检查远端 HEAD。",
                              "Cannot rule out the remote default branch. Check the remote HEAD before syncing.")
            case .exists:
                return L10n.t("远程新名称或对应的跟踪引用已存在，请检查后换一个名称。",
                              "The new remote name or its tracking ref already exists. Check it and choose another name.")
            case .nameEncoding:
                return L10n.t("远端可能改变此名称的字符编码，导致上游跟踪失效。请改用预组合字符（NFC）或取消同步远端。未执行重命名。",
                              "The remote may normalize this name and break upstream tracking. Use a precomposed (NFC) name or turn off remote sync. Nothing was renamed.")
            case .unavailable:
                return L10n.t("无法核实远程分支，未执行改名。请检查连接和访问权限。",
                              "Could not verify remote branches. Nothing was renamed. Check connectivity and access.")
            case .rejected:
                return L10n.t("同步被拒绝，未执行本地改名。请检查远端变化、分支保护、钩子和原子推送支持。",
                              "Sync was refused. Local rename was skipped. Check remote changes, branch protection, hooks and atomic push support.")
            }
        }
    }

    // No transport commands or guessed remote names during preview.
    static func branchRenameRemotePlan(at path: String, for branch: GitBranch,
                                       runner: GitRunner = .shared) async throws -> BranchRenameRemotePlan? {
        guard !branch.isRemote, !branch.objectID.isEmpty,
              let dir = resolveGitDirectory(at: path) else { throw BranchRenameError.changed }
        let common = resolveGitCommonDirectory(gitDirectory: dir)
        let plan = try await readRenamePlan(at: path, branch: branch, runner: runner)
        guard let plan else { return nil }
        try await checkRenameConfig(at: path, common: common, from: branch.shortName, to: nil, runner: runner)
        for peer in try await otherWorktreeConfigDirs(at: path, gitDir: dir, common: common, runner: runner) {
            try await checkRenameConfig(at: path, common: common, from: branch.shortName, to: nil,
                                        runner: runner, worktreeDir: peer)
        }
        return plan
    }

    private static func readRenamePlan(at path: String, branch: GitBranch, movedTo: String? = nil,
                                       runner: GitRunner) async throws -> BranchRenameRemotePlan? {
        let name = branch.shortName
        let keys = #"^(branch\..*\.(remote|merge|pushremote)|remote\..*\.(fetch|push|mirror)|remote\.pushdefault)$"#
        let config = try await runner.run(args: ["config", "--null", "--get-regexp", keys], in: path, allowFailure: true)
        guard config.succeeded || config.exitCode == 1 else { throw RenameRemoteError.unsafe }
        var settings: [String: [String]] = [:]
        for record in config.stdout.split(separator: "\0") {
            let pair = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            settings[String(pair[0]), default: []].append(pair.count == 2 ? String(pair[1]) : "")
        }
        guard let merges = settings["branch.\(name).merge"] else { return nil }
        guard merges.count == 1, let ref = merges.first, ref.hasPrefix("refs/heads/"),
              let remotes = settings["branch.\(name).remote"], remotes.count == 1,
              let remote = remotes.first, !remote.isEmpty, remote != ".", !remote.hasPrefix("-"),
              !remote.contains(":"), !remote.contains("\u{fffd}"), !ref.contains("\u{fffd}") else {
            throw RenameRemoteError.unsafe
        }
        let old = String(ref.dropFirst("refs/heads/".count))
        let prefix = "refs/remotes/\(remote)/"
        // Both tracking refs must map one-to-one. Never guess a destination for custom fetch maps.
        let map = "refs/heads/*:\(prefix)*"
        let fetch = settings["remote.\(remote).fetch"]
        let pushRemote = settings["branch.\(name).pushremote"] ?? settings["remote.pushdefault"] ?? [remote]
        guard fetch == ["+" + map] || fetch == [map], pushRemote == [remote],
              settings["remote.\(remote).push"] == nil,
              (settings["remote.\(remote).mirror"] ?? []).allSatisfy({ ["false", "no", "off", "0"].contains($0.lowercased()) })
        else { throw RenameRemoteError.unsafe }

        let format = "%(refname)%09%(objectname)%09%(symref)%09%(HEAD)%09%(upstream)%09%(upstream:remotename)%09%(upstream:remoteref)"
        let heads = try await runner.run(args: ["for-each-ref", "--format=" + format, "refs/heads"],
                                         in: path, allowFailure: true)
        guard heads.succeeded else { throw RenameRemoteError.unsafe }
        var verified = false
        for row in heads.stdout.split(separator: "\n") {
            let fields = row.components(separatedBy: "\t")
            guard fields.count == 7 else { throw RenameRemoteError.unsafe }
            let other = String(fields[0].dropFirst("refs/heads/".count))
            if other.utf8.elementsEqual(name.utf8) {
                guard fields[1] == branch.objectID, fields[2].isEmpty, (fields[3] == "*") == branch.isCurrent,
                      fields[4] == prefix + old, fields[5] == remote, fields[6] == ref else { throw RenameRemoteError.changed }
                verified = true
            } else if fields[4] == prefix + old ||
                        (settings["branch.\(other).remote"]?.contains(remote) == true &&
                         settings["branch.\(other).merge"]?.contains(ref) == true) {
                throw RenameRemoteError.shared
            }
        }
        guard verified else { throw RenameRemoteError.changed }
        try await checkSharedWorktreeUpstream(at: path, source: name, remote: remote, ref: ref, runner: runner)
        let trackingRef = prefix + (movedTo ?? old)
        let tracking = try await runner.run(
            args: ["for-each-ref", "--format=%(refname)%09%(objectname)%09%(symref)", "--", trackingRef],
            in: path, allowFailure: true
        )
        let fields = tracking.stdout.components(separatedBy: "\t")
        guard tracking.succeeded, fields.count == 3, fields[0] == trackingRef,
              !fields[1].isEmpty, fields[2] == "\n" else { throw RenameRemoteError.changed }

        let read = try await runner.run(args: ["remote", "get-url", "--all", "--", remote], in: path, allowFailure: true)
        let write = try await runner.run(args: ["remote", "get-url", "--push", "--all", "--", remote], in: path, allowFailure: true)
        let urls = read.stdout.components(separatedBy: "\n")
        guard read.succeeded, write.succeeded, read.stdout.utf8.elementsEqual(write.stdout.utf8),
              urls.count == 2, urls[1].isEmpty, !urls[0].isEmpty, !urls[0].contains("\u{fffd}") else {
            throw RenameRemoteError.unsafe
        }
        // Match the hook's actual URL without storing credentials in the plan, script or environment.
        // Include the line ending to match exactly one get-url --push --all record.
        // hash-object without -w only computes the ID and never stores the bytes.
        let endpoint = try await runner.run(args: ["hash-object", "--stdin"], in: path,
                                            stdinData: Data(write.stdout.utf8), allowFailure: true)
        let id = endpoint.stdout.trimmingCharacters(in: .newlines)
        guard endpoint.succeeded, !id.isEmpty else { throw RenameRemoteError.unsafe }
        return .init(remoteName: remote, oldName: old, path: path, localName: name, localTip: branch.objectID,
                     isCurrent: branch.isCurrent, endpointID: id, remoteTip: fields[1])
    }

    private static func checkSharedWorktreeUpstream(at path: String, source: String, remote: String, ref: String,
                                                   runner: GitRunner) async throws {
        guard let dir = resolveGitDirectory(at: path) else { throw BranchRenameError.changed }
        let common = resolveGitCommonDirectory(gitDirectory: dir)
        let peers = try await otherWorktreeConfigDirs(at: path, gitDir: dir, common: common, runner: runner)
        // Let Git resolve each worktree's effective upstreams. Stale settings for deleted
        // branches cannot block a rename because only existing local heads are enumerated.
        for peer in peers {
            let heads = try await runner.run(
                args: ["--git-dir=\(peer)", "for-each-ref",
                       "--format=%(refname)%09%(upstream:remotename)%09%(upstream:remoteref)", "refs/heads"],
                in: path, allowFailure: true
            )
            guard heads.succeeded else { throw RenameRemoteError.unsafe }
            for row in heads.stdout.split(separator: "\n") {
                let fields = row.components(separatedBy: "\t")
                guard fields.count == 3 else { throw RenameRemoteError.unsafe }
                if fields[0] != "refs/heads/" + source, fields[1] == remote, fields[2] == ref {
                    throw RenameRemoteError.shared
                }
            }
        }
    }

    static func renameWithUpstream(at path: String, branch: GitBranch, to newName: String,
                                   plan: BranchRenameRemotePlan, runner: GitRunner) async throws {
        guard path == plan.path, try await readRenamePlan(at: path, branch: branch, runner: runner) == plan
        else { throw RenameRemoteError.changed }
        guard !newName.utf8.elementsEqual(plan.oldName.utf8) else {
            return try await moveLocalBranch(at: path, from: branch.shortName, to: newName, runner: runner)
        }
        // A server can accept a decomposed ref and later advertise it as NFC.
        // Git cannot negotiate that behavior. Never silently rewrite the selected name.
        guard newName.utf8.elementsEqual(newName.precomposedStringWithCanonicalMapping.utf8) else {
            throw RenameRemoteError.nameEncoding
        }
        try await verifyRemoteRename(at: path, plan: plan, to: newName, runner: runner)
        // Network I/O can outlive the local selection, its checkout or the configured URL.
        try await validateBranchRename(at: path, branch: branch, to: newName, runner: runner)
        guard try await readRenamePlan(at: path, branch: branch, runner: runner) == plan else { throw RenameRemoteError.changed }
        try await pushRemoteRename(at: path, plan: plan, to: newName, runner: runner)

        // No rollback push. On success Git has moved the local tracking ref, but branch.merge still names the old one.
        var recovery = BranchRenameRecoveryError.remoteOnly
        do {
            try await validateBranchRename(at: path, branch: branch, to: newName, runner: runner)
            guard try await readRenamePlan(at: path, branch: branch, movedTo: newName, runner: runner) == plan else {
                throw recovery
            }
            recovery = .localUnverified
            try await moveLocalBranch(at: path, from: branch.shortName, to: newName, runner: runner)
            recovery = .upstreamUnverified
            let mergeKey = "branch.\(newName).merge"
            let old = try await runner.run(args: ["config", "--get-all", mergeKey], in: path)
            guard old.stdout == plan.oldRef + "\n" else { throw recovery }
            let ref = "refs/heads/" + newName
            try await runner.run(args: ["config", "--local", "--fixed-value", mergeKey, ref, plan.oldRef], in: path)
            let check = try await runner.run(
                args: ["for-each-ref", "--format=%(objectname)%09%(upstream:remotename)%09%(upstream:remoteref)", ref],
                in: path
            )
            guard check.stdout == "\(branch.objectID)\t\(plan.remoteName)\t\(ref)\n" else { throw recovery }
        } catch { throw recovery }
    }

    private static func verifyRemoteRename(at path: String, plan: BranchRenameRemotePlan, to newName: String,
                                           runner: GitRunner) async throws {
        let target = "refs/heads/" + newName
        let tracking = "refs/remotes/\(plan.remoteName)/\(newName)"
        let existing = try await runner.run(args: ["show-ref", "--verify", "--quiet", tracking], in: path, allowFailure: true)
        guard existing.exitCode == 1 else { throw RenameRemoteError.exists }
        let result = try await runner.run(
            args: ["ls-remote", "--symref", "--", plan.remoteName, "HEAD", plan.oldRef, target],
            in: path, allowFailure: true
        )
        guard result.succeeded else { throw RenameRemoteError.unavailable }
        let lines = result.stdout.split(separator: "\n")
        let heads = lines.filter { $0.hasPrefix("ref: refs/heads/") && $0.hasSuffix("\tHEAD") }
        guard heads.count == 1, heads.first != "ref: \(plan.oldRef)\tHEAD" else { throw RenameRemoteError.protected }
        guard !lines.contains(where: { $0.hasSuffix("\t" + target) }) else { throw RenameRemoteError.exists }
        guard lines.contains("\(plan.remoteTip)\t\(plan.oldRef)") else { throw RenameRemoteError.changed }
    }
}
