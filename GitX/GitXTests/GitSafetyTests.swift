import Foundation
import SwiftUI
import Testing
@testable import GitX

@MainActor
struct GitSafetyTests {
    private struct Demo {
        let root: URL
        var path: String { root.path }
        let local = "work/演示"
        let upstream = "release/team/演示"
        func bare(_ remote: String) -> String { path + "/.git/\(remote).git" }

        @discardableResult
        func git(_ args: String...) async throws -> String {
            let result = try await GitRunner.shared.run(args: args, in: path)
            return result.stdout.trimmingCharacters(in: .newlines)
        }

        func write(_ name: String, _ text: String) throws {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        func read(_ name: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        }

        func addRemote(_ name: String) async throws {
            let url = bare(name)
            try await git("init", "--bare", "--template=", "-b", "main", url)
            try await git("remote", "add", name, url)
            try #require(try await git("remote", "get-url", "--all", name) == url)
            try #require(try await git("remote", "get-url", "--push", "--all", name) == url)
        }

        func tip(_ branch: String, on remote: String = "team") async throws -> String {
            try await git("--git-dir=\(bare(remote))", "for-each-ref", "--format=%(objectname)", "refs/heads/\(branch)")
        }

        @discardableResult
        func trackUpstream(diverge: Bool = false) async throws -> String {
            try await addRemote("team")
            try await git("commit", "--allow-empty", "-m", "Demo base")
            try await git("push", "-u", "team", "HEAD:refs/heads/\(upstream)")
            let base = try await git("rev-parse", "HEAD")
            if diverge {
                try await git("commit", "--allow-empty", "--amend", "-m", "Rewritten demo")
            } else {
                try await git("commit", "--allow-empty", "-m", "Demo work")
            }
            return base
        }

        // Create an independent child with a published base and one unpushed
        // commit. No cloning, inherited templates or network remotes.
        func stageUnpublishedSubmodule(first: Bool, mismatched: Bool) async throws -> String {
            try await addRemote("team")
            let url = bare("child")
            try await git("init", "--bare", "--template=", "-b", local, url)
            try await git("init", "--template=", "-b", local, "child")
            let top = try await git("-C", "child", "rev-parse", "--show-toplevel")
            let expected = root.appendingPathComponent("child").resolvingSymlinksInPath()
            try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == expected.path)
            try #require(try await git("-C", "child", "remote").isEmpty)
            try await git("-C", "child", "remote", "add", "team", url)
            try #require(try await git("-C", "child", "remote", "get-url", "--all", "team") == url)
            try #require(try await git("-C", "child", "remote", "get-url", "--push", "--all", "team") == url)
            try await git("-C", "child", "config", "user.name", "Demo")
            try await git("-C", "child", "config", "user.email", "demo@example.invalid")
            try await git("-C", "child", "config", "commit.gpgsign", "false")
            try await git("-C", "child", "commit", "--allow-empty", "-m", "Published")
            try await git("-C", "child", "push", "-u", "team", local)
            try await git("submodule", "add", "--", url, "child")
            try await git("commit", "-m", "Parent base")
            if !first {
                try await git("push", "-u", "team", "HEAD:refs/heads/\(mismatched ? upstream : local)")
            }
            try await git("-C", "child", "commit", "--allow-empty", "-m", "Unpublished")
            try await git("add", "child")
            return try await git("-C", "child", "rev-parse", "HEAD")
        }

        func installHook(_ name: String, script: String) throws {
            let relative = ".git/hooks/\(name)"
            try write(relative, "#!/bin/sh\n" + script + "\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/" + relative)
        }

        @MainActor func workspace() -> (AppStore, RepositoryWorkspaceModel) {
            let store = AppStore(persistence: RepoStorePersistence(baseDirectory: root.appendingPathComponent(".git/store")))
            store.settings.autoRefreshEnabled = false
            store.settings.changesViewMode = .staging
            return (store, RepositoryWorkspaceModel(repository: SavedRepository(name: "Safety Demo", path: path), appStore: store))
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("GitX Safety Demo \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let demo = Demo(root: root)
        try await demo.git("init", "--template=", "-b", demo.local, ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path)
        try #require(try await demo.git("remote").isEmpty)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/hooks"), withIntermediateDirectories: true)
        try await demo.git("config", "core.hooksPath", demo.path + "/.git/hooks")
        try await demo.git("config", "user.name", "Demo")
        try await demo.git("config", "user.email", "demo@example.invalid")
        try await demo.git("config", "commit.gpgsign", "false")
        try await demo.git("config", "push.default", "simple")
        try await demo.git("config", "push.autoSetupRemote", "false")
        try await body(demo)
    }

    @Test(arguments: [true, false])
    func firstCommitKeepsUnselectedBlobAndWorkingCopy(reject: Bool) async throws {
        try await withDemo { demo in
            try demo.write("pick1.txt", "outside staged")
            try demo.write("staged.txt", "selected staged")
            try await demo.git("add", "--", "pick1.txt", "staged.txt")
            try demo.write("pick1.txt", "outside edited")
            try demo.write("staged.txt", "selected edited")
            try demo.write("pick[1].txt", "literal name")
            let before = try await demo.git("ls-files", "--stage", "-z")
            let blob = try await demo.git("rev-parse", ":pick1.txt")
            let files = try await GitService.workingChanges(at: demo.path).changes.filter { $0.path != "pick1.txt" }
            try #require(files.count == 2)
            if reject {
                try demo.installHook("pre-commit", script: "exit 1")
                await #expect(throws: GitError.self) {
                    try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "Rejected")
                }
                #expect(await !GitService.hasHeadCommit(at: demo.path))
                #expect(try await demo.git("ls-files", "--stage", "-z") == before)
                #expect(try await demo.git("ls-files", "--others") == "pick[1].txt")
            } else {
                try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "First selection")
                #expect(try await demo.git("ls-tree", "-r", "--name-only", "HEAD") == "pick[1].txt\nstaged.txt")
                #expect(try await demo.git("show", "HEAD:staged.txt") == "selected edited")
                #expect(try await demo.git("diff", "--cached", "--name-only") == "pick1.txt")
            }
            #expect(try await demo.git("rev-parse", ":pick1.txt") == blob)
            #expect(try await demo.git("show", ":pick1.txt") == "outside staged")
            #expect(try demo.read("pick1.txt") == "outside edited")
            #expect(try demo.read("pick[1].txt") == "literal name")
            #expect(try demo.read("staged.txt") == "selected edited")
        }
    }

    @Test func failedPreparationDoesNotAttemptACommit() async throws {
        try await withDemo { demo in
            try demo.write("inside", "new")
            let files = try await GitService.workingChanges(at: demo.path).changes
            try demo.write("outside", "staged")
            try await demo.git("add", "outside")
            try demo.write("outside", "edited")
            try demo.installHook("pre-commit", script: "touch .git/attempted")
            try demo.write(".git/index.lock", "busy")
            await #expect(throws: GitError.self) {
                try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "Blocked")
            }
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/.git/attempted"))
            #expect(try demo.read(".git/index.lock") == "busy")
            #expect(try await demo.git("show", ":outside") == "staged")
            #expect(try demo.read("outside") == "edited")
            #expect(await !GitService.hasHeadCommit(at: demo.path))
        }
    }

    @Test func existingHeadRenameAmendAndUntrackedFailurePreserveOtherIndexEntries() async throws {
        try await withDemo { demo in
            try demo.write("before", "renamed")
            try await demo.git("add", "before")
            try await demo.git("commit", "-m", "Base")
            try await demo.git("mv", "before", "after")
            try demo.write("other", "other staged")
            try await demo.git("add", "other")
            try demo.write("other", "other edited")
            try demo.write("new", "new")
            let files = try await GitService.workingChanges(at: demo.path).changes.filter { $0.path != "other" }
            let index = try await demo.git("ls-files", "--stage")
            await #expect(throws: GitError.self) {
                try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "")
            }
            #expect(try await demo.git("ls-files", "--stage") == index)
            try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "Amended", amend: true)
            #expect(try await demo.git("rev-list", "--count", "HEAD") == "1")
            #expect(try await demo.git("ls-tree", "--name-only", "HEAD") == "after\nnew")
            #expect(try await demo.git("show", ":other") == "other staged")
            #expect(try demo.read("other") == "other edited")
        }
    }

    @Test(arguments: [true, false])
    func directoryRowNeverSweepsInLaterStagedFiles(hasHead: Bool) async throws {
        try await withDemo { demo in
            if hasHead { try await demo.git("commit", "--allow-empty", "-m", "Base") }
            try FileManager.default.createDirectory(at: demo.root.appendingPathComponent("folder/子目录"),
                                                    withIntermediateDirectories: true)
            try demo.write("folder/子目录/inside", "chosen")
            let selection = try await GitService.workingChanges(at: demo.path).changes
            try #require(selection.map(\.path) == ["folder/"])
            try demo.write("folder/outside", "staged later")
            try await demo.git("add", "folder/outside")
            let blob = try await demo.git("rev-parse", ":folder/outside")
            try demo.write("folder/outside", "edited later")

            try await GitService.commitSelectedFiles(at: demo.path, files: selection, message: "Only untracked leaves")
            #expect(try await demo.git("ls-tree", "-r", "--name-only", "-z", "HEAD") == "folder/子目录/inside\0")
            #expect(try await demo.git("rev-parse", ":folder/outside") == blob)
            #expect(try demo.read("folder/outside") == "edited later")
        }
    }

    @Test func emptyUntrackedSelectionDoesNotFallBackToStagedFiles() async throws {
        try await withDemo { demo in
            try demo.write("file", "staged by another action")
            let files = try await GitService.workingChanges(at: demo.path).changes
            try await demo.git("add", "file")
            try demo.write("file", "edited")
            await #expect(throws: GitError.self) {
                try await GitService.commitSelectedFiles(at: demo.path, files: files, message: "Stale")
            }
            #expect(await !GitService.hasHeadCommit(at: demo.path))
            #expect(try await demo.git("show", ":file") == "staged by another action")
            #expect(try demo.read("file") == "edited")
        }
    }

    @Test func copiedFileNeverIncludesChangesToItsSource() async throws {
        try await withDemo { demo in
            try await demo.git("config", "status.renames", "copies")
            try demo.write("source", "original\n")
            try await demo.git("add", "source")
            try await demo.git("commit", "-m", "Base")
            try demo.write("copy", "original\n")
            try demo.write("source", "source staged")
            try await demo.git("add", "source", "copy")
            try demo.write("source", "source edited")
            let changes = try await GitService.workingChanges(at: demo.path).changes
            let copy = try #require(changes.first { $0.indexKind == .copied && $0.oldPath == "source" })
            try await GitService.commitSelectedFiles(at: demo.path, files: [copy], message: "Copy alone")
            #expect(try await demo.git("show", "HEAD:copy") == "original")
            #expect(try await demo.git("show", "HEAD:source") == "original")
            #expect(try await demo.git("show", ":source") == "source staged")
            #expect(try demo.read("source") == "source edited")
        }
    }

    @Test(arguments: ["mapping", "urls", "matching"], ["same", "first", "commit"])
    func abnormalPushSettingsAreRejectedBeforeContactingAnyRemote(setting: String, action: String) async throws {
        try await withDemo { demo in
            try await demo.addRemote("origin")
            try await demo.git("commit", "--allow-empty", "-m", "Base")
            if action != "first" { try await demo.git("push", "-u", "origin", "HEAD") }
            let base = try await demo.tip(demo.local, on: "origin")
            try await demo.git("commit", "--allow-empty", "-m", "Local work")
            switch setting {
            case "mapping":
                try await demo.git("config", "remote.origin.push", "refs/heads/\(demo.local):refs/heads/release")
            case "urls":
                try await demo.git("init", "--bare", "--template=", demo.bare("other"))
                try await demo.git("remote", "set-url", "--push", "origin", demo.bare("origin"))
                try await demo.git("remote", "set-url", "--add", "--push", "origin", demo.bare("other"))
                let urls = try await demo.git("remote", "get-url", "--push", "--all", "origin")
                try #require(urls == demo.bare("origin") + "\n" + demo.bare("other"))
            default:
                try await demo.git("config", "push.default", "matching")
            }
            let config = try await demo.git("config", "--local", "--list", "-z")
            try demo.installHook("pre-push", script: "touch .git/push-attempted")
            let (store, model) = demo.workspace()
            if action == "commit" {
                try demo.write("note", "local only")
                try await demo.git("add", "note")
                await model.refreshStatusAndChanges()
                model.commitSummary = "Keep this commit"
                model.pushAfterCommit = true
                await model.submitCommit()
                #expect(try await demo.git("show", "HEAD:note") == "local only")
                #expect(model.changes.isEmpty)
                #expect(model.errorMessage?.contains(L10n.t("本地提交成功", "Committed locally")) == true)
            } else {
                await model.push()
            }
            #expect(store.toast == nil)
            #expect(model.errorMessage != nil)
            #expect(model.pendingPush == nil)
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/.git/push-attempted"))
            #expect(try await demo.git("config", "--local", "--list", "-z") == config)
            #expect(try await demo.tip(demo.local, on: "origin") == base)
            #expect(try await demo.tip("release", on: "origin").isEmpty)
            if setting == "urls" { #expect(try await demo.tip(demo.local, on: "other").isEmpty) }
        }
    }

    @Test func firstPushNeedsOneRemoteAndNeverRetriesARejection() async throws {
        try await withDemo { demo in
            try await demo.addRemote("origin")
            try await demo.addRemote("fork")
            try await demo.git("commit", "--allow-empty", "-m", "First")
            try demo.installHook("pre-push", script: "echo tried >> .git/attempts\necho --set-upstream >&2\nexit 1")
            await #expect(throws: GitService.PushError.self) { try await GitService.push(at: demo.path) }
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/.git/attempts"))
            try await demo.git("config", "remote.pushDefault", "fork")
            await #expect(throws: GitError.self) { try await GitService.push(at: demo.path) }
            #expect(try demo.read(".git/attempts") == "tried\n")
            #expect(try await demo.tip(demo.local, on: "origin").isEmpty)
            #expect(try await demo.tip(demo.local, on: "fork").isEmpty)
            try demo.installHook("pre-push", script: "exit 0")
            try await GitService.push(at: demo.path)
            #expect(try await demo.git("config", "branch.\(demo.local).remote") == "fork")
            #expect(try await demo.tip(demo.local, on: "origin").isEmpty)
            #expect(try await !demo.tip(demo.local, on: "fork").isEmpty)
        }
    }

    @Test func remoteAdvanceRejectsAnAlreadyConfirmedLease() async throws {
        try await withDemo { demo in
            try await demo.trackUpstream(diverge: true)
            let plan = try await GitService.pushPlan(at: demo.path, forceWithLease: true)
            let ref = "refs/heads/\(demo.upstream)"
            // Move the bare server's tip independently, without updating the local tracking ref.
            try await demo.git("--git-dir=\(demo.bare("team"))", "config", "user.name", "Demo")
            try await demo.git("--git-dir=\(demo.bare("team"))", "config", "user.email", "demo@example.invalid")
            let competing = try await demo.git("--git-dir=\(demo.bare("team"))", "commit-tree", "\(ref)^{tree}",
                                               "-p", ref, "-m", "Someone else advanced")
            try await demo.git("--git-dir=\(demo.bare("team"))", "update-ref", ref, competing)
            await #expect(throws: GitError.self) {
                try await GitService.push(at: demo.path, choice: plan, target: .upstream)
            }
            #expect(try await demo.tip(demo.upstream) == competing)
            #expect(try await demo.tip(demo.local).isEmpty)
        }
    }

    @Test func longDestinationSheetFitsWithoutOpeningAWindow() async throws {
        try await withDemo { demo in
            try await demo.trackUpstream()
            let long = "example/" + String(repeating: "long-component/", count: 20) + "终点"
            try await demo.git("config", "branch.\(demo.local).merge", "refs/heads/\(long)")
            let (store, model) = demo.workspace()
            await model.push(forceWithLease: true)
            let request = try #require(model.pendingPush)
            #expect(request.choice.upstreamLabel == "team/\(long)")
            for language in AppLanguage.allCases {
                let view = BranchPushSheet(model: model, request: request)
                    .environment(store).environment(\.appLanguage, language)
                let host = NSHostingView(rootView: view)
                #expect(host.fittingSize.width == 484)
                #expect(host.fittingSize.height > 350)
                #expect(host.fittingSize.height < 570)
            }
            model.cancelPush(request)
            #expect(model.pendingPush == nil)
        }
    }

    @Test(arguments: ["first", "same", "upstream", "create"])
    func submoduleCheckBlocksUntilPublishedThenFollowsAnnotatedTags(route: String) async throws {
        try await withDemo { demo in
            let mismatched = route == "upstream" || route == "create"
            let child = try await demo.stageUnpublishedSubmodule(first: route == "first", mismatched: mismatched)
            try await demo.git("commit", "-m", "Reference unpublished child")
            try await demo.git("tag", "-a", "annotated", "-m", "Follow this tag")
            try await demo.git("tag", "lightweight")
            try await demo.git("config", "push.followTags", "true")
            try await demo.git("config", "push.recurseSubmodules", "check")
            let before = try await demo.git("--git-dir=\(demo.bare("team"))", "for-each-ref")
            let plan = try await GitService.pushPlan(at: demo.path)
            let target: BranchPush.Target? = mismatched ? (route == "create" ? .sameName : .upstream) : nil
            await #expect(throws: GitError.self) {
                try await GitService.push(at: demo.path, choice: plan, target: target)
            }
            #expect(try await demo.git("--git-dir=\(demo.bare("team"))", "for-each-ref") == before)
            #expect(try await demo.tip(demo.local, on: "child") != child)

            try await demo.git("-C", "child", "push", "team", demo.local)
            try await GitService.push(at: demo.path, choice: plan, target: target)
            #expect(try await demo.tip(route == "upstream" ? demo.upstream : demo.local) == plan.tip)
            let tags = try await demo.git("--git-dir=\(demo.bare("team"))", "tag", "--list")
            #expect(tags == "annotated")
            #expect(try await demo.git("config", "--get", "push.recurseSubmodules") == "check")
        }
    }

    @Test(arguments: ["first", "same", "commit", "upstream"], ["only", "on-demand"])
    func recursivePushRespectsParentScopeAndChildTargets(route: String, mode: String) async throws {
        try await withDemo { demo in
            let child = try await demo.stageUnpublishedSubmodule(first: route == "first", mismatched: route == "upstream")
            try await demo.git("config", "push.recurseSubmodules", mode)
            let parentBefore = try await demo.git("--git-dir=\(demo.bare("team"))", "for-each-ref")
            let childBefore = try await demo.git("--git-dir=\(demo.bare("child"))", "for-each-ref")
            let (store, model) = demo.workspace()
            if route == "commit" {
                await model.refreshStatusAndChanges()
                model.commitSummary = "Commit child pointer"
                model.pushAfterCommit = true
                await model.submitCommit()
                #expect(try await demo.git("log", "-1", "--format=%s") == "Commit child pointer")
            } else {
                try await demo.git("commit", "-m", "Child pointer")
                await model.push()
                if let request = model.pendingPush {
                    await model.confirmPush(request, target: .upstream)
                }
            }

            let parentAfter = try await demo.git("--git-dir=\(demo.bare("team"))", "for-each-ref")
            if route == "upstream" {
                #expect(model.errorMessage?.contains(L10n.t("子模块", "submodule")) == true)
                #expect(parentAfter == parentBefore)
                #expect(try await demo.git("--git-dir=\(demo.bare("child"))", "for-each-ref") == childBefore)
            } else {
                #expect(model.errorMessage == nil)
                #expect(try await demo.tip(demo.local, on: "child") == child)
                if mode == "only" {
                    #expect(parentAfter == parentBefore)
                    #expect(store.toast?.message.contains(L10n.t("主仓库未推送", "parent repository was not pushed")) == true)
                    if route == "first" { #expect(try await demo.git("branch", "--format=%(upstream)").isEmpty) }
                } else {
                    let head = try await demo.git("rev-parse", "HEAD")
                    #expect(try await demo.tip(demo.local) == head)
                }
            }
            #expect(try await demo.git("config", "push.recurseSubmodules") == mode)
        }
    }

    @Test(arguments: [true, false])
    func cancellationAndExpiredConfirmationNeverStartPush(force: Bool) async throws {
        try await withDemo { demo in
            let base = try await demo.trackUpstream()
            try demo.installHook("pre-push", script: "touch .git/push-attempted")
            let (store, model) = demo.workspace()
            await model.push(forceWithLease: force)
            let initial = try #require(model.pendingPush)
            #expect(initial.choice.local == demo.local)
            #expect(initial.choice.upstreamLabel == "team/\(demo.upstream)")
            #expect(initial.choice.sameNameLabel == "team/\(demo.local)")
            #expect(initial.choice.forceWithLease == force)
            #expect(initial.choice.tip == (try await demo.git("rev-parse", "HEAD")))
            model.cancelPush(initial)
            await model.push(forceWithLease: force)
            let current = try #require(model.pendingPush)
            await model.confirmPush(initial, target: .upstream)
            #expect(model.pendingPush?.id == current.id)
            model.cancelPush(current)
            #expect(model.pendingPush == nil)
            #expect(store.toast == nil)
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/.git/push-attempted"))
            #expect(try await demo.tip(demo.upstream) == base)
            #expect(try await demo.tip(demo.local).isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func confirmedUpstreamUpdatesOnlyTheNamedRef(force: Bool) async throws {
        try await withDemo { demo in
            let base = try await demo.trackUpstream(diverge: force)
            try await demo.git("config", "push.default", "upstream")
            let (store, model) = demo.workspace()
            await model.push(forceWithLease: force)
            let request = try #require(model.pendingPush)
            #expect(try await demo.tip(demo.upstream) == base)
            await model.confirmPush(request, target: .upstream)
            #expect(model.errorMessage == nil)
            #expect(model.pendingPush == nil)
            #expect(store.toast?.isError == false)
            #expect(try await demo.tip(demo.upstream) == request.choice.tip)
            #expect(try await demo.tip(demo.local).isEmpty)
            #expect(try await demo.git("config", "branch.\(demo.local).merge") == "refs/heads/\(demo.upstream)")
            #expect(model.statusSummary.aheadCount == 0)
        }
    }

    @Test func sameNameRespectsPushRemoteAndNeverOverwrites() async throws {
        try await withDemo { demo in
            let base = try await demo.trackUpstream()
            try await demo.addRemote("fork")
            try await demo.git("config", "branch.\(demo.local).pushRemote", "fork")
            let (store, model) = demo.workspace()
            await model.push()
            let request = try #require(model.pendingPush)
            try #require(request.choice.sameNameLabel == "fork/\(demo.local)")
            await model.confirmPush(request, target: .sameName)
            #expect(store.toast?.isError == false)
            #expect(try await demo.tip(demo.local, on: "fork") == request.choice.tip)
            #expect(try await demo.tip(demo.upstream) == base)
            #expect(try await demo.tip(demo.local).isEmpty)
            #expect(try await demo.git("config", "branch.\(demo.local).remote") == "team")
            #expect(try await demo.git("config", "branch.\(demo.local).merge") == "refs/heads/\(demo.upstream)")
            try await demo.git("commit", "--allow-empty", "-m", "Later work")
            await model.push(forceWithLease: true)
            let next = try #require(model.pendingPush)
            await model.confirmPush(next, target: .sameName)
            #expect(model.errorMessage != nil)
            #expect(try await demo.tip(demo.local, on: "fork") == request.choice.tip)
            #expect(try await demo.tip(demo.upstream) == base)
        }
    }

    @Test(arguments: ["branch", "commit", "upstream", "url", "lease", "pushRemote", "ambiguous"])
    func staleChoicesCannotPush(change: String) async throws {
        try await withDemo { demo in
            let base = try await demo.trackUpstream()
            try await demo.addRemote("fork")
            let choice = try await GitService.pushPlan(at: demo.path, forceWithLease: true)
            try demo.installHook("pre-push", script: "touch .git/push-attempted")
            switch change {
            case "branch": try await demo.git("switch", "-c", "another")
            case "commit": try await demo.git("commit", "--allow-empty", "-m", "New tip")
            case "upstream": try await demo.git("config", "branch.\(demo.local).merge", "refs/heads/another")
            case "url": try await demo.git("remote", "set-url", "--push", "team", demo.bare("fork"))
            case "lease": try await demo.git("update-ref", "refs/remotes/team/\(demo.upstream)", "HEAD")
            case "pushRemote": try await demo.git("config", "remote.pushDefault", "fork")
            default: try await demo.git("config", "--add", "branch.\(demo.local).merge", "refs/heads/extra")
            }
            await #expect(throws: GitService.PushError.self) {
                try await GitService.push(at: demo.path, choice: choice, target: .upstream)
            }
            #expect(!FileManager.default.fileExists(atPath: demo.path + "/.git/push-attempted"))
            #expect(try await demo.tip(demo.upstream) == base)
            #expect(try await demo.tip(demo.upstream, on: "fork").isEmpty)
        }
    }

    @Test(arguments: ["cancel", "confirm", "reject"])
    func commitAndPushPreservesLocalSuccess(action: String) async throws {
        try await withDemo { demo in
            let base = try await demo.trackUpstream()
            try demo.write("note", "committed")
            try await demo.git("add", "--", "note")
            let (store, model) = demo.workspace()
            await model.refreshStatusAndChanges()
            model.commitSummary = "Commit before asking"
            model.pushAfterCommit = true
            await model.submitCommit()
            let request = try #require(model.pendingPush)
            #expect(request.afterCommit)
            #expect(model.statusSummary.lastCommitHash == request.choice.tip)
            #expect(model.changes.isEmpty)
            #expect(model.commitSummary.isEmpty)
            #expect(try await demo.tip(demo.upstream) == base)
            if action == "cancel" {
                model.cancelPush(request)
                #expect(store.toast?.message == L10n.t("本地提交成功，已取消推送", "Committed locally. Push cancelled."))
            } else {
                if action == "reject" {
                    try demo.installHook("pre-push", script: "echo --set-upstream >&2\necho tried >> .git/attempts\nexit 1")
                }
                await model.confirmPush(request, target: .upstream)
                if action == "reject" {
                    #expect(model.errorMessage?.contains(L10n.t("本地提交成功", "Committed locally")) == true)
                    #expect(try demo.read(".git/attempts") == "tried\n")
                } else {
                    #expect(model.errorMessage == nil)
                    #expect(store.toast?.isError == false)
                }
            }
            #expect(model.pendingPush == nil)
            #expect(try await demo.git("show", "HEAD:note") == "committed")
            #expect(try await demo.tip(demo.upstream) == (action == "confirm" ? request.choice.tip : base))
            #expect(try await demo.tip(demo.local).isEmpty)
        }
    }

    @Test func firstPushSameNameAndTagsKeepNativeBehavior() async throws {
        try await withDemo { demo in
            try await demo.addRemote("origin")
            try await demo.git("commit", "--allow-empty", "-m", "First")
            let (store, model) = demo.workspace()
            await model.push()
            #expect(model.pendingPush == nil)
            #expect(model.errorMessage == nil)
            #expect(try await demo.git("config", "branch.\(demo.local).merge") == "refs/heads/\(demo.local)")
            try await demo.git("commit", "--allow-empty", "-m", "Second")
            let second = try await demo.git("rev-parse", "HEAD")
            await model.push()
            #expect(model.pendingPush == nil)
            #expect(try await demo.tip(demo.local, on: "origin") == second)
            try await demo.git("config", "branch.\(demo.local).merge", "refs/heads/other")
            try await demo.git("commit", "--allow-empty", "-m", "Tag only")
            try await demo.git("tag", "demo-tag")
            await model.push(tags: true)
            #expect(model.errorMessage == nil)
            #expect(store.toast?.isError == false)
            #expect(model.pendingPush == nil)
            #expect(try await demo.tip(demo.local, on: "origin") == second)
            #expect(try await demo.tip("other", on: "origin").isEmpty)
            let tag = try await demo.git("--git-dir=\(demo.bare("origin"))", "rev-parse", "refs/tags/demo-tag")
            #expect(tag == (try await demo.git("rev-parse", "HEAD")))
        }
    }
}
