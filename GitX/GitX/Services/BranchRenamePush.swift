import Foundation

extension GitService {
    static func pushRemoteRename(at path: String, plan: BranchRenameRemotePlan, to name: String,
                                 runner: GitRunner) async throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("GitX-Rename-\(UUID())", isDirectory: true)
        let hooks = try await runner.run(args: ["rev-parse", "--path-format=absolute", "--git-path", "hooks/pre-push"],
                                         in: path, allowFailure: true)
        let paths = hooks.stdout.components(separatedBy: "\n")
        guard hooks.succeeded, paths.count == 2, paths[0].hasPrefix("/"), !paths[0].contains("\u{fffd}") else {
            throw RenameRemoteError.unsafe
        }
        let original = paths[0]
        let target = "refs/heads/" + name
        let tip = plan.remoteTip
        let zero = String(repeating: "0", count: tip.count)
        let create = "\(tip) \(tip) \(target) \(zero)\n"
        let delete = "(delete) \(zero) \(plan.oldRef) \(tip)\n"
        do {
            try files.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw RenameRemoteError.unsafe }
        defer { try? files.removeItem(at: dir) }
        do {
            let hook = dir.appendingPathComponent("pre-push")
            try Data(renamePushGuard.utf8).write(to: hook)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
            guard files.isExecutableFile(atPath: hook.path) else { throw RenameRemoteError.unsafe }
            try Data((create + delete).utf8).write(to: dir.appendingPathComponent("forward"))
            try Data((delete + create).utf8).write(to: dir.appendingPathComponent("reverse"))
            // Keep the local tracking-ref transaction hook active too.
            let transaction = URL(fileURLWithPath: original).deletingLastPathComponent().appendingPathComponent("reference-transaction")
            if files.isExecutableFile(atPath: transaction.path) {
                try files.createSymbolicLink(at: dir.appendingPathComponent("reference-transaction"), withDestinationURL: transaction)
            }
        } catch { throw RenameRemoteError.unsafe }

        try Task.checkCancellation()
        let result: GitCommandResult
        do {
            result = try await runner.run(
                args: ["-c", "core.hooksPath=\(dir.path)", "push", "--atomic", "--porcelain",
                       "--no-follow-tags", "--recurse-submodules=no",
                       "--force-with-lease=\(plan.oldRef):\(tip)", "--force-with-lease=\(target):",
                       "--", plan.remoteName, "\(tip):\(target)", ":\(plan.oldRef)"],
                in: path, allowFailure: true,
                extraEnvironment: ["GITX_RENAME_ORIGINAL": files.isExecutableFile(atPath: original) ? original : "",
                                   "GITX_RENAME_REMOTE": plan.remoteName, "GITX_RENAME_ENDPOINT": plan.endpointID]
            )
        } catch { throw BranchRenameRecoveryError.unknown }

        let lines = result.stdout.split(separator: "\n")
        let checked = files.fileExists(atPath: dir.appendingPathComponent("checked").path)
        let refused = files.fileExists(atPath: dir.appendingPathComponent("refused").path)
        // Atomicity is per destination. A later hook refusing a second URL cannot
        // prove that a previously authorized update did not reach the first server.
        if checked && refused { throw BranchRenameRecoveryError.unknown }
        if !result.succeeded, refused || confirmedRenameRefusal(result) {
            throw RenameRemoteError.rejected
        }
        guard result.succeeded, checked,
              lines.contains(where: { $0.hasPrefix("*\t\(tip):\(target)\t") }),
              lines.contains(where: { $0.hasPrefix("-\t:\(plan.oldRef)\t") }) else {
            throw BranchRenameRecoveryError.unknown
        }
    }

    // "!" also covers [remote failure] when the server applied updates but its
    // report was lost. An incomplete or unfamiliar report is never safe to retry.
    static func confirmedRenameRefusal(_ result: GitCommandResult) -> Bool {
        if result.stdout.isEmpty,
           result.stderr.split(separator: "\n").contains("fatal: the receiving end does not support --atomic push") {
            return true
        }
        let updates = result.stdout.split(separator: "\n").filter { $0.dropFirst().first == "\t" }
        return updates.count == 2 && updates.allSatisfy { line in
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3, fields[0] == "!" else { return false }
            return fields[2].hasPrefix("[rejected]") || fields[2].hasPrefix("[remote rejected]")
        }
    }

    // Leases alone don't suffice: if the target appears at the same OID, Git omits
    // creation as "up to date". Require both negotiated updates, in either order.
    // All ref names and OIDs are data, never shell source. Restore the caller's
    // config before invoking its original hook with the same argv and stdin.
    private static let renamePushGuard = #"""
    #!/bin/sh
    set -eu
    dir=${0%/*}
    : > "$dir/refused"
    [ ! -f "$dir/attempted" ] || exit 1
    : > "$dir/attempted"
    [ "$#" -eq 2 ] && [ "$1" = "$GITX_RENAME_REMOTE" ] || exit 1
    endpoint=$(printf '%s\n' "$2" | git hash-object --stdin)
    [ "$endpoint" = "$GITX_RENAME_ENDPOINT" ] || exit 1
    configured=$(git remote get-url --push --all -- "$1" | git hash-object --stdin)
    [ "$configured" = "$GITX_RENAME_ENDPOINT" ] || exit 1
    unset GITX_RENAME_REMOTE GITX_RENAME_ENDPOINT
    /bin/cat > "$dir/updates"
    /usr/bin/cmp -s "$dir/updates" "$dir/forward" || /usr/bin/cmp -s "$dir/updates" "$dir/reverse" || exit 1
    if [ -n "$GITX_RENAME_ORIGINAL" ]; then
        setting="'core.hooksPath'='$dir'"
        case "$GIT_CONFIG_PARAMETERS" in
            "$setting") unset GIT_CONFIG_PARAMETERS ;;
            *" $setting") GIT_CONFIG_PARAMETERS=${GIT_CONFIG_PARAMETERS%" $setting"} ;;
            *) exit 1 ;;
        esac
        "$GITX_RENAME_ORIGINAL" "$@" < "$dir/updates"
    fi
    : > "$dir/checked"
    /bin/rm "$dir/refused"
    """#
}
