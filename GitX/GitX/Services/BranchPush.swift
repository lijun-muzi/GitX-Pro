import Foundation

/// Full refs come from Git, never from splitting a display name on the first slash.
private struct PushSource: Equatable, Sendable {
    let ref: String
    let tip: String
    let trackingRef: String
    let remote: String
    let mergeRef: String
    let pushRemote: String
    let setUpstream: Bool
    let submoduleMode: String

    var local: String { String(ref.dropFirst("refs/heads/".count)) }
    var needsChoice: Bool { !mergeRef.isEmpty && !mergeRef.utf8.elementsEqual(ref.utf8) }
}

/// Capture both displayed destinations, including their actual push URLs.
struct BranchPush: Equatable, Sendable {
    enum Target: Sendable { case upstream, sameName }

    let path: String
    let forceWithLease: Bool
    fileprivate let source: PushSource
    fileprivate let upstreamURL: String?
    fileprivate let sameNameURL: String
    fileprivate let expectedTip: String?

    var local: String { source.local }
    var tip: String { source.tip }
    var needsChoice: Bool { source.needsChoice }
    var onlySubmodules: Bool { source.submoduleMode == "only" }
    var upstreamLabel: String { source.remote + "/" + source.mergeRef.dropFirst("refs/heads/".count) }
    var sameNameLabel: String { source.pushRemote + "/" + local }
}

extension GitService {
    struct PushError: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        static var changed: Self {
            Self(message: L10n.t("分支、提交或推送目标已变化，请重新推送。",
                                 "The branch, commit or destination changed. Start the push again."))
        }

        static var ambiguous: Self {
            Self(message: L10n.t("无法确认唯一的推送目标，请检查上游和远端配置。",
                                 "Cannot identify a single push destination. Check the upstream and remote settings."))
        }
    }

    // Read only the settings that affect branch routing. Preserve repeated
    // values (especially branch.merge and remote.push), including empty ones.
    private static func pushSettings(at path: String) async throws -> [String: [String]] {
        let keys = "^(branch[.].*[.]merge|remote[.].*[.](push|mirror)|push[.](default|autosetupremote|recursesubmodules)|submodule[.]recurse)$"
        let config = try await GitRunner.shared.run(
            args: ["config", "--null", "--get-regexp", keys], in: path, allowFailure: true
        )
        if config.exitCode == 1 && config.stdout.isEmpty && config.stderr.isEmpty { return [:] }
        guard config.succeeded else { throw PushError.ambiguous }
        var settings = [String: [String]]()
        for record in config.stdout.split(separator: "\0") {
            let pair = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            settings[String(pair[0]), default: []].append(pair.count == 2 ? String(pair[1]) : "true")
        }
        return settings
    }

    private static func pushSource(at path: String) async throws -> PushSource {
        let git = GitRunner.shared
        let head = try await git.run(args: ["symbolic-ref", "--quiet", "HEAD"], in: path, allowFailure: true)
        let ref = head.stdout.trimmingCharacters(in: .newlines)
        guard head.succeeded, ref.hasPrefix("refs/heads/") else {
            throw PushError(message: L10n.t("请先切换到本地分支再推送。", "Switch to a local branch before pushing."))
        }
        let name = String(ref.dropFirst("refs/heads/".count))
        let format = ["%(HEAD)", "%(refname)", "%(objectname)", "%(upstream)", "%(upstream:remotename)",
                      "%(upstream:remoteref)", "%(push:remotename)"].joined(separator: "%09")
        async let settings = pushSettings(at: path)
        let info = try await git.run(args: ["for-each-ref", "--format=\(format)", ref], in: path)
        let fields = info.stdout.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
        guard fields.count == 7, fields[0] == "*", fields[1] == ref, !fields[2].isEmpty else {
            throw PushError(message: L10n.t("无法确认当前分支的提交，请先创建提交或刷新仓库。",
                                            "No current branch tip found. Create a commit or refresh the repository."))
        }

        // Without a matching fetch refspec Git can report empty upstream atoms
        // even for a configured merge. Never mistake that for a first push.
        let config = try await settings
        let merges = config["branch.\(name).merge"] ?? []
        if merges.isEmpty {
            guard fields[3].isEmpty, fields[5].isEmpty else { throw PushError.changed }
        } else {
            guard merges == [fields[5]], fields[5].hasPrefix("refs/heads/"),
                  fields[3].hasPrefix("refs/"), !fields[4].isEmpty, fields[4] != "." else {
                throw PushError.ambiguous
            }
        }
        var remote = fields[6].isEmpty ? fields[4] : fields[6]
        if remote.isEmpty {
            let remotes = try await git.run(args: ["remote"], in: path).stdout.split(separator: "\n")
            guard remotes.count == 1 else { throw PushError.ambiguous }
            remote = String(remotes[0])
        }
        guard remote != "." else { throw PushError.ambiguous }
        let mode = config["push.default"]?.last?.lowercased() ?? "simple"
        let autoSetup = config["push.autosetupremote"]?.last?.lowercased() ?? "false"
        let recurse = config["submodule.recurse"]?.last?.lowercased() ?? "false"
        let submodules = config["push.recursesubmodules"]?.last?.lowercased()
            ?? (["true", "yes", "on", "1"].contains(recurse) ? "on-demand" : "no")
        let setUpstream = submodules != "only" && merges.isEmpty
            && (mode != "current" || ["true", "yes", "on", "1"].contains(autoSetup))
        if merges.isEmpty || fields[5].utf8.elementsEqual(ref.utf8) {
            guard ["simple", "current", "upstream", "tracking"].contains(mode),
                  !(["upstream", "tracking"].contains(mode) && !merges.isEmpty && remote != fields[4]) else {
                throw PushError(message: L10n.t("push.default=\(mode) 无法确定单一同名目标，已停止推送。",
                                               "push.default=\(mode) does not identify a single same-name destination. Push stopped."))
            }
            guard config["remote.\(remote).push"] == nil else {
                throw PushError(message: L10n.t("远端配置了自定义映射 remote.\(remote).push，已停止推送。",
                                               "Custom remote.\(remote).push mapping detected. Push stopped."))
            }
        }
        for destination in Set([remote, fields[4]]) where !destination.isEmpty {
            let mirror = config["remote.\(destination).mirror"]?.last?.lowercased() ?? "false"
            guard ["false", "off", "no", "0"].contains(mirror) else { throw PushError.ambiguous }
        }
        return PushSource(ref: ref, tip: fields[2], trackingRef: fields[3], remote: fields[4],
                          mergeRef: fields[5], pushRemote: remote, setUpstream: setUpstream, submoduleMode: submodules)
    }

    private static func singlePushURL(at path: String, remote: String) async throws -> String {
        let urls = try await GitRunner.shared.run(args: ["remote", "get-url", "--push", "--all", "--", remote], in: path)
        let lines = urls.stdout.split(separator: "\n")
        guard lines.count == 1, urls.stdout == lines[0] + "\n" else {
            throw PushError(message: L10n.t("远端 \(remote) 没有唯一的推送地址，已停止推送。",
                                            "Remote \(remote) has no single push URL. Push stopped."))
        }
        return urls.stdout
    }

    static func pushPlan(at path: String, forceWithLease: Bool = false) async throws -> BranchPush {
        let source = try await pushSource(at: path)
        // Git forwards a named refspec to the submodules. A destination
        // selected for this repository does not authorize renaming their branches.
        if source.needsChoice && source.submoduleMode == "only" {
            throw PushError(message: L10n.t(
                "push.recurseSubmodules=only 只推送子模块。无法确认子模块的异名目标，请在子模块中单独推送。",
                "push.recurseSubmodules=only pushes submodules only. Push from each submodule to confirm its own destination."
            ))
        }
        let sameNameURL = try await singlePushURL(at: path, remote: source.pushRemote)
        var upstreamURL: String?
        if source.needsChoice && source.remote != source.pushRemote {
            upstreamURL = try await singlePushURL(at: path, remote: source.remote)
        }
        var expectedTip: String?
        if forceWithLease && source.needsChoice {
            // Pin the lease to what the user reviewed, even if an automatic fetch runs later.
            let tracked = try await GitRunner.shared.run(
                args: ["rev-parse", "--verify", "--quiet", "--end-of-options", source.trackingRef],
                in: path, allowFailure: true
            )
            guard tracked.succeeded || tracked.exitCode == 1 else { throw PushError.ambiguous }
            expectedTip = tracked.stdout.trimmingCharacters(in: .newlines)
        }
        return BranchPush(path: path, forceWithLease: forceWithLease, source: source,
                          upstreamURL: upstreamURL, sameNameURL: sameNameURL, expectedTip: expectedTip)
    }

    static func push(at path: String, choice: BranchPush, target: BranchPush.Target? = nil) async throws {
        guard path == choice.path, choice.needsChoice == (target != nil),
              try await pushPlan(at: path, forceWithLease: choice.forceWithLease) == choice else {
            throw PushError.changed
        }
        let upstream = target == .upstream
        let remote = upstream ? choice.source.remote : choice.source.pushRemote
        let destination = upstream ? choice.source.mergeRef : choice.source.ref
        // The refspec limits branch routing. Let Git apply the user's tag
        // following and submodule policy, including checks that can veto a push.
        var args = ["push"]
        if choice.onlySubmodules { args.append("--recurse-submodules=only") }
        if target == .sameName {
            // Creation only. Never overwrite an existing branch, even on a force push.
            args.append("--force-with-lease=\(destination):")
        } else if let expected = choice.expectedTip {
            args.append("--force-with-lease=\(destination):\(expected)")
        } else if choice.forceWithLease {
            args.append("--force-with-lease=\(destination)")
        }
        // Both -u and on-demand submodule pushes need a named local ref.
        // An explicit choice still pins the exact commit reviewed in the sheet.
        if choice.source.setUpstream { args.append("--set-upstream") }
        let source = choice.needsChoice ? choice.tip : choice.source.ref
        args += ["--", remote, "\(source):\(destination)"]
        do {
            try await GitRunner.shared.run(args: args, in: path)
        } catch let error as GitError where choice.needsChoice && choice.source.submoduleMode == "on-demand" {
            // Keep Git's diagnostic and never retry a failed recursive push with a moving ref.
            let hint = L10n.t(
                "异名推送固定到已确认的提交。若 Git 需要递归推送子模块，请先在子模块中推送，再重试。",
                "This push pins the confirmed commit. If Git needs a branch for an on-demand submodule push, push that submodule first and retry."
            )
            throw PushError(message: "\(error.localizedDescription)\n\(hint)")
        }
    }

    static func push(at path: String, tags: Bool = false, forceWithLease: Bool = false) async throws {
        if tags {
            var args = ["push", "--tags"]
            if forceWithLease { args.append("--force-with-lease") }
            try await GitRunner.shared.run(args: args, in: path)
            return
        }
        let plan = try await pushPlan(at: path, forceWithLease: forceWithLease)
        try await push(at: path, choice: plan)
    }
}
